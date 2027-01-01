#include "bake_internal.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <iostream>
#include <unordered_map>
#include <set>
#include <stdexcept>
#include <tuple>

namespace h3nav::detail {
namespace {
float horizontal(Vec3 a, Vec3 b) { return std::hypot(b.x - a.x, b.y - a.y); }

Vec3 mix(Vec3 a, Vec3 b, float t) {
    return {a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t};
}

// Compact, uneroded solid spans are retained from the tile rasterizer. Probe the
// standing capsule, including its rounded ends, against every touched column.
class Clearance {
  public:
    Clearance(const CollisionGrid &grid, const Agent &agent, const Geometry &geo)
        : grid(grid), agent(agent), geo(geo) {}

    bool clear(Vec3 foot, float heightScale = 1.0f) {
        const auto &s = grid.settings;
        const float r = agent.radius;
        const float h = std::max(2.0f * r, agent.height * heightScale);
        Vec3 center{foot.x, foot.y, foot.z + h * .5f};
        if (geo.forbidden(center))
            return false;
        const float x = foot.x, z = -foot.y;
        int xmin = cell(x - r), xmax = cell(x + r), zmin = cell(z - r), zmax = cell(z + r);
        for (int iz = zmin; iz <= zmax; ++iz) {
            float dz = std::max({iz * s.cellSize - z, z - (iz + 1) * s.cellSize, 0.0f});
            for (int ix = xmin; ix <= xmax; ++ix) {
                float dx = std::max({ix * s.cellSize - x, x - (ix + 1) * s.cellSize, 0.0f});
                float inside = r * r - dx * dx - dz * dz;
                if (inside <= 0)
                    continue;
                auto [tx, cx] = divmod(ix, s.tileCells);
                auto [tz, cz] = divmod(iz, s.tileCells);
                if (last != TileCoord{tx, tz}) {
                    last = {tx, tz};
                    auto it = grid.tiles.find(last);
                    tile = it == grid.tiles.end() ? nullptr : &it->second;
                }
                if (!tile)
                    continue;
                int i = cz * s.tileCells + cx;
                float cap = r - std::sqrt(inside);
                // Ground is displaced by up to two voxels in contour/detail fitting.
                float bottom = foot.z + cap + 2 * s.cellHeight;
                float top = foot.z + h - cap;
                for (auto j = tile->columns[i]; j < tile->columns[i + 1]; ++j) {
                    auto [low, high] = tile->spans[j];
                    if (tile->base + low * s.cellHeight >= top)
                        break;
                    if (tile->base + high * s.cellHeight > bottom)
                        return false;
                }
            }
        }
        return true;
    }

  private:
    int cell(float p) const { return static_cast<int>(std::floor(p / grid.settings.cellSize)); }
    static std::pair<int, int> divmod(int i, int n) {
        int q = i / n, r = i % n;
        return r < 0 ? std::make_pair(q - 1, r + n) : std::make_pair(q, r);
    }
    const CollisionGrid &grid;
    const Agent &agent;
    const Geometry &geo;
    TileCoord last{std::numeric_limits<int>::max(), 0};
    const SolidTile *tile = nullptr;
};

struct Nearby : dtPolyQuery {
    std::vector<dtPolyRef> refs;
    void process(const dtMeshTile *, dtPoly **, dtPolyRef *batch, int count) override {
        refs.insert(refs.end(), batch, batch + count);
    }
};

class Movement {
  public:
    Movement(const Geometry &geo, const Agent &agent, const CollisionGrid &grid, Mesh &mesh)
        : asset(geo), agent(agent), settings(grid.settings), mesh(mesh), solid(grid, agent, geo) {
        if (dtStatusFailed(query.init(mesh.nav.get(), 256)))
            throw std::runtime_error("Initializing movement queries failed");
    }

    void generate() {
        for (const auto &portal : asset.teleporters) {
            auto start = nearest(portal.start, 1.5f, 1.5f);
            auto end = nearest(portal.end, 1.5f, 1.5f);
            if (start.distance <= 1.5f && end.distance <= 1.5f)
                connect(LinkKind::Teleport, start, end);
        }
        for (const auto &launcher : asset.launchers)
            addLaunch(launcher);
        const dtNavMesh &nav = *mesh.nav;
        for (int i = 0; i < nav.getMaxTiles(); ++i) {
            const auto *tile = nav.getTile(i);
            if (!tile || !tile->header)
                continue;
            auto base = nav.getPolyRefBase(tile);
            for (int p = 0; p < tile->header->polyCount; ++p)
                ledges(base | p, *tile, tile->polys[p]);
        }
        simplifyLedges(nav);
    }

  private:
    Snap nearest(Vec3 p, float radius, float vertical) const {
        auto v = detour(p);
        const float extents[] = {radius, vertical, radius};
        dtPolyRef ref = 0;
        float surface[3]{};
        if (dtStatusFailed(query.findNearestPoly(v.data(), extents, &filter, &ref, surface)) || !ref)
            return {0, {}, std::numeric_limits<float>::infinity()};
        Vec3 q = halo(surface);
        return {ref, q, std::hypot(horizontal(p, q), p.z - q.z)};
    }

    bool connect(LinkKind kind, Snap from, Snap to) {
        if (!from.ref || !to.ref || (from.ref == to.ref && kind != LinkKind::Teleport))
            return false;
        if ((kind == LinkKind::Jump || kind == LinkKind::Drop) &&
            !linked.emplace(kind, from.ref, to.ref).second)
            return false;
        mesh.links.push_back({kind, from.ref, to.ref, from.position, to.position});
        return true;
    }

    // Resolve a short attempted capsule displacement against the rasterized
    // collision. Split blocked motion into tangential components so a
    // head impact ends the rise while horizontal momentum still carries the
    // biped out of the shaft.
    Vec3 move(Vec3 from, Vec3 to) {
        if (solid.clear(to))
            return to;
        Vec3 p = from;
        Vec3 horizontalStep{to.x, to.y, from.z};
        if (solid.clear(horizontalStep))
            p = horizontalStep;
        else {
            if (solid.clear({to.x, p.y, p.z}))
                p.x = to.x;
            if (solid.clear({p.x, to.y, p.z}))
                p.y = to.y;
        }
        if (solid.clear({p.x, p.y, to.z}))
            p.z = to.z;
        return p;
    }

    bool clearSegment(Vec3 a, Vec3 b) {
        float distance = std::hypot(horizontal(a, b), b.z - a.z);
        int steps = std::max(1, static_cast<int>(std::ceil(distance / (.7f * settings.cellSize))));
        for (int i = 0; i <= steps; ++i)
            if (!solid.clear(mix(a, b, static_cast<float>(i) / steps)))
                return false;
        return true;
    }

    enum class LaunchResult { NoEntry, BlockedEntry, BlockedField, NoLanding, Landed };

    LaunchResult fly(const LaunchPath &launch) {
        Vec3 pos = launch.origin;
        Snap start = nearest(pos, 1.5f, 1.5f);
        if (start.distance > 1.5f)
            return LaunchResult::NoEntry;
        float apex = .5f * agent.jumpVelocity * agent.jumpVelocity / agent.gravity;
        if (pos.z < start.position.z - agent.step || pos.z > start.position.z + apex ||
            !clearSegment(start.position, pos))
            return LaunchResult::BlockedEntry;
        Vec3 last = pos;
        float vz = launch.velocity.z;
        for (size_t j = 0; j < launch.trace.size(); ++j) {
            const Vec3 &p = launch.trace[j];
            float d = std::hypot(horizontal(last, p), p.z - last.z);
            int steps = std::max(1, int(std::ceil(d / (settings.cellSize * .7f))));
            Vec3 delta{(p.x - last.x) / steps, (p.y - last.y) / steps, (p.z - last.z) / steps};
            bool headContact = false;
            for (int k = 0; k < steps; ++k) {
                Vec3 target{pos.x + delta.x, pos.y + delta.y, pos.z + delta.z};
                pos = move(pos, target);
                headContact = target.z > pos.z + .00001f;
            }
            if (headContact && j + 1 == launch.trace.size())
                vz = std::min(0.f, vz);
            // Never follow the integrated field after a collision has displaced
            // the capsule far enough that the force no longer models its motion.
            if (std::hypot(horizontal(pos, p), pos.z - p.z) > agent.height * 1.5f) {
                return LaunchResult::BlockedField;
            }
            last = p;
        }
        if (launch.trace.empty())
            pos = launch.exit;

        std::set<dtPolyRef> landed;
        const Vec3 exit = pos;
        // A nearly vertical launch can have several reachable upper walkways.
        // Try measured exit momentum first, plus limited post-apex air steering.
        int choices = horizontal({}, launch.velocity) < 1.5f * agent.runSpeed ? 9 : 1;
        for (int i = 0; i < choices; ++i) {
            float angle = (i - 1) * .7853981634f;
            float steerX = i ? std::cos(angle) * agent.runSpeed : 0;
            float steerY = i ? std::sin(angle) * agent.runSpeed : 0;
            Vec3 velocity{launch.velocity.x, launch.velocity.y, vz};
            float t = 0;
            pos = exit;
            while (t < std::max(0.f, vz / agent.gravity) + 8) {
                float speed = std::hypot(velocity.x, velocity.y, velocity.z);
                float dt = std::min(1 / 30.f, settings.cellSize * .7f / std::max(1.f, speed));
                if (i && velocity.z <= 0) {
                    float dx = steerX - velocity.x, dy = steerY - velocity.y;
                    float fraction =
                        std::min(1.f, agent.airAcceleration * dt / std::max(.0001f, std::hypot(dx, dy)));
                    velocity.x += dx * fraction;
                    velocity.y += dy * fraction;
                }
                Vec3 target{pos.x + dt * velocity.x, pos.y + dt * velocity.y,
                            pos.z + velocity.z * dt - .5f * agent.gravity * dt * dt};
                if (target.z < pos.z) {
                    // A floor at the first descending contact must support the
                    // standing agent; nav erosion offsets ledges by about one radius.
                    float reach = agent.radius + settings.cellSize * 2;
                    Snap landing = nearest(target, reach, agent.step + settings.cellHeight);
                    if (landing.ref && horizontal(target, landing.position) <= reach &&
                        landing.position.z <= pos.z + settings.cellHeight * 2 &&
                        landing.position.z >= target.z - settings.cellHeight * 2) {
                        const bool moved =
                            horizontal(start.position, landing.position) > agent.radius * 3 ||
                            std::abs(start.position.z - landing.position.z) > agent.step;
                        if (moved && !landed.count(landing.ref) && clearSegment(pos, landing.position) &&
                            connect(LinkKind::Lift, start, landing))
                            landed.insert(landing.ref);
                        break;
                    }
                }
                Vec3 next = move(pos, target);
                if (next.z != target.z) {
                    if (target.z < pos.z)
                        break;
                    velocity.z = 0;
                }
                velocity.z -= agent.gravity * dt;
                pos = next;
                t += dt;
            }
        }
        return landed.empty() ? LaunchResult::NoLanding : LaunchResult::Landed;
    }

    void addLaunch(const Launcher &launcher) {
        const size_t before = mesh.links.size();
        size_t candidate = 0;
        auto result = fly(launcher.primary);
        while (result != LaunchResult::Landed && candidate < launcher.alternatives.size()) {
            // Every alternative restarts the tagged force integration at zero
            // velocity. A buried entry cannot lend momentum to a higher exit.
            result = std::max(result, fly(launcher.alternatives[candidate++]));
        }
        auto o = launcher.primary.origin;
        std::clog << "launcher " << o.x << ' ' << o.y << ' ' << o.z;
        if (result == LaunchResult::Landed) {
            std::clog << " resting seed " << candidate << " links " << mesh.links.size() - before;
        } else {
            const char *reasons[] = {"entry out of snap range", "blocked at entry",
                                     "blocked in force field", "no walkable ballistic landing"};
            std::clog << ' ' << reasons[static_cast<int>(result)];
        }
        std::clog << '\n';
    }

    bool walkableDirect(Snap from, Snap to) const {
        auto a = detour(from.position), b = detour(to.position);
        float t = 0, normal[3];
        dtPolyRef path[32];
        int count = 0;
        dtStatus status =
            query.raycast(from.ref, a.data(), b.data(), &filter, &t, normal, path, &count, 32);
        return dtStatusSucceed(status) && count && t >= 1 && path[count - 1] == to.ref;
    }

    bool trajectory(Vec3 a, Vec3 b, bool drop, bool crouchJump = false) {
        float distance = horizontal(a, b), dz = b.z - a.z;
        // A drop starts at the eroded nav boundary. The capsule moves over the
        // remaining lip on foot before free fall begins.
        float runout = drop ? std::min(distance * .5f, 2 * agent.radius + settings.cellSize) : 0;
        float vz = drop ? 0 : agent.jumpVelocity;
        // Halo 3 crouch-jump tucks the Spartan's legs at jump apex (+24% of standing height).
        float tuck = (!drop && crouchJump) ? agent.height * 0.24f : 0.0f;
        float effDz = dz - tuck;
        float disc = vz * vz - 2 * agent.gravity * effDz;
        if (disc < 0)
            return false;
        float flight = (vz + std::sqrt(disc)) / agent.gravity;
        if (flight <= 0 || distance - runout > agent.runSpeed * flight)
            return false;
        float speed = (distance - runout) / flight;
        if (speed < .0001f)
            return false;
        float ground = runout / speed;
        float duration = flight + ground;
        auto at = [&](float fraction) {
            float t = duration * fraction;
            float air = std::max(0.0f, t - ground);
            float airFrac = flight > 1e-4f ? std::clamp(air / flight, 0.0f, 1.0f) : 0.0f;
            float lift = tuck * std::sin(airFrac * 1.5707963f);
            Vec3 p = mix(a, b, fraction);
            p.z = a.z + vz * air - .5f * agent.gravity * air * air + lift;
            return p;
        };
        auto clearAt = [&](float fraction) {
            float hScale = (crouchJump && fraction > 0.15f && fraction < 0.96f) ? 0.74f : 1.0f;
            return solid.clear(at(fraction), hScale);
        };
        if (!clearAt(.5f) || !clearAt(.25f) || !clearAt(.75f) || !solid.clear(b, 1.0f))
            return false;
        // Space samples by < one voxel, even at peak descent speed.
        float maxSpeed = std::hypot(speed, std::max(vz, std::abs(vz - agent.gravity * flight)));
        int steps =
            std::max(1, static_cast<int>(std::ceil(duration * maxSpeed / (.7f * settings.cellSize))));
        for (int i = 0; i <= steps; ++i)
            if (!clearAt(static_cast<float>(i) / steps))
                return false;
        return true;
    }

    void examine(Snap start, Vec3 outward) {
        float apex = .5f * agent.jumpVelocity * agent.jumpVelocity / agent.gravity;
        float crouchApex = apex + agent.height * 0.24f;
        // Limit optional drop links to four normal jump heights. This is a
        // route-generation budget, independent of game fall-damage rules.
        float maxDrop = 4 * apex;
        float time = (agent.jumpVelocity +
                      std::sqrt(agent.jumpVelocity * agent.jumpVelocity + 2 * agent.gravity * maxDrop)) /
                     agent.gravity;
        float reach = agent.runSpeed * time;
        Vec3 center = start.position;
        center.z += (crouchApex - maxDrop) * .5f;
        auto q = detour(center);
        float extents[] = {reach, (crouchApex + maxDrop) * .5f + settings.cellHeight, reach};
        Nearby nearby;
        if (dtStatusFailed(query.queryPolygons(q.data(), extents, &filter, &nearby)))
            throw std::runtime_error("Querying landing candidates failed");
        for (auto ref : nearby.refs) {
            if (ref == start.ref)
                continue;
            if (linked.count({LinkKind::Jump, start.ref, ref}) ||
                linked.count({LinkKind::Drop, start.ref, ref}))
                continue;
            for (float offset : {agent.radius * 4, agent.radius * 8, agent.radius * 14}) {
                Vec3 aim = start.position;
                aim.x += outward.x * offset;
                aim.y += outward.y * offset;
                auto probe = detour(aim);
                float point[3];
                if (dtStatusFailed(query.closestPointOnPoly(ref, probe.data(), point, nullptr)))
                    continue;
                Snap end{ref, halo(point), 0};
                float dx = end.position.x - start.position.x, dy = end.position.y - start.position.y;
                float distance = std::hypot(dx, dy), dz = end.position.z - start.position.z;
                if (dz > crouchApex || dz < -maxDrop || distance > reach || distance < agent.radius ||
                    dx * outward.x + dy * outward.y < .65f * distance)
                    continue;
                if (walkableDirect(start, end))
                    break;
                if (dz < -agent.step && trajectory(start.position, end.position, true)) {
                    connect(LinkKind::Drop, start, end);
                    break;
                }
                if ((dz <= apex && trajectory(start.position, end.position, false, false)) ||
                    trajectory(start.position, end.position, false, true)) {
                    connect(LinkKind::Jump, start, end);
                    break;
                }
            }
        }
    }

    // Reduce candidate actions by walking component and locality. Keep a jump
    // within one component only if the ordinary walking route is substantially
    // longer (e.g. jumping down from an upper deck beside a staircase).
    bool shortWalk(const Link &link) {
        auto a = detour(link.start), b = detour(link.end);
        dtPolyRef corridor[64];
        int n = 0;
        auto status = query.findPath(link.from, link.to, a.data(), b.data(), &filter, corridor, &n, 64);
        if (dtStatusFailed(status) || !n || corridor[n - 1] != link.to)
            return false;
        float points[66 * 3];
        int count = 0;
        status =
            query.findStraightPath(a.data(), b.data(), corridor, n, points, nullptr, nullptr, &count, 66);
        if (dtStatusFailed(status) || dtStatusDetail(status, DT_PARTIAL_RESULT))
            return false;
        float length = 0;
        for (int i = 1; i < count; ++i) {
            auto p = halo(points + 3 * (i - 1)), q = halo(points + 3 * i);
            length += std::hypot(horizontal(p, q), q.z - p.z);
        }
        float direct = std::hypot(horizontal(link.start, link.end), link.start.z - link.end.z);
        return length < direct * 2.0f + agent.runSpeed;
    }

    void simplifyLedges(const dtNavMesh &nav) {
        std::unordered_map<dtPolyRef, dtPolyRef> region;
        for (int i = 0; i < nav.getMaxTiles(); ++i) {
            const auto *tile = nav.getTile(i);
            if (!tile || !tile->header)
                continue;
            for (int p = 0; p < tile->header->polyCount; ++p) {
                auto root = nav.getPolyRefBase(tile) | p;
                if (!region.emplace(root, root).second)
                    continue;
                std::vector<dtPolyRef> stack{root};
                while (!stack.empty()) {
                    const dtMeshTile *t;
                    const dtPoly *poly;
                    nav.getTileAndPolyByRefUnsafe(stack.back(), &t, &poly);
                    stack.pop_back();
                    for (auto k = poly->firstLink; k != DT_NULL_LINK; k = t->links[k].next) {
                        auto dest = t->links[k].ref;
                        if (region.emplace(dest, root).second)
                            stack.push_back(dest);
                    }
                }
            }
        }
        std::stable_sort(mesh.links.begin(), mesh.links.end(), [](auto &a, auto &b) {
            if (a.kind != b.kind)
                return a.kind < b.kind;
            return horizontal(a.start, a.end) < horizontal(b.start, b.end);
        });
        std::vector<Link> keep;
        using Cell = std::tuple<dtPolyRef, dtPolyRef, int, int>;
        std::map<Cell, std::vector<size_t>> sites;
        const float spacing = agent.runSpeed; // one second of running between alternatives
        for (auto &l : mesh.links) {
            if (l.kind == LinkKind::Teleport || l.kind == LinkKind::Lift) {
                keep.push_back(l);
                continue;
            }
            int x = static_cast<int>(std::floor(l.start.x / spacing));
            int y = static_cast<int>(std::floor(l.start.y / spacing));
            auto r = region.at(l.from), s = region.at(l.to);
            bool close = false;
            for (int iy = y - 1; iy <= y + 1 && !close; ++iy) {
                for (int ix = x - 1; ix <= x + 1 && !close; ++ix) {
                    auto it = sites.find({r, s, ix, iy});
                    if (it == sites.end())
                        continue;
                    for (size_t index : it->second) {
                        auto &a = keep[index];
                        if (horizontal(a.start, l.start) < spacing && horizontal(a.end, l.end) < spacing &&
                            std::abs(a.start.z - l.start.z) < agent.height &&
                            std::abs(a.end.z - l.end.z) < agent.height) {
                            close = true;
                            break;
                        }
                    }
                }
            }
            if (close || (r == s && shortWalk(l)))
                continue;
            sites[{r, s, x, y}].push_back(keep.size());
            keep.push_back(l);
        }
        mesh.links.swap(keep);
    }

    void ledges(dtPolyRef ref, const dtMeshTile &tile, const dtPoly &poly) {
        Vec3 center{};
        for (int i = 0; i < poly.vertCount; ++i) {
            Vec3 p = halo(&tile.verts[3 * poly.verts[i]]);
            center.x += p.x / poly.vertCount;
            center.y += p.y / poly.vertCount;
        }
        // Only actual wall segments, including partial portals at tile seams.
        float segments[DT_VERTS_PER_POLYGON * 16 * 6];
        int count = 0;
        dtStatus status =
            query.getPolyWallSegments(ref, &filter, segments, nullptr, &count, DT_VERTS_PER_POLYGON * 16);
        if (dtStatusFailed(status) || dtStatusDetail(status, DT_BUFFER_TOO_SMALL))
            throw std::runtime_error("Collecting polygon boundaries failed");
        for (int i = 0; i < count; ++i) {
            Vec3 a = halo(segments + 6 * i), b = halo(segments + 6 * i + 3);
            float length = horizontal(a, b);
            if (length < settings.cellSize)
                continue;
            Vec3 normal{(b.y - a.y) / length, (a.x - b.x) / length, 0};
            if ((center.x - a.x) * normal.x + (center.y - a.y) * normal.y > 0) {
                normal.x = -normal.x;
                normal.y = -normal.y;
            }
            int samples = std::max(1, static_cast<int>(std::ceil(length / (agent.radius * 6))));
            for (int j = 0; j < samples; ++j) {
                Vec3 edge = mix(a, b, (j + .5f) / samples);
                edge.x -= normal.x * settings.cellSize * .3f;
                edge.y -= normal.y * settings.cellSize * .3f;
                auto p = detour(edge);
                float point[3];
                if (dtStatusFailed(query.closestPointOnPoly(ref, p.data(), point, nullptr)))
                    continue;
                examine({ref, halo(point), 0}, normal);
            }
        }
    }

    const Geometry &asset;
    const Agent &agent;
    const BakeSettings &settings;
    Mesh &mesh;
    Clearance solid;
    dtNavMeshQuery query;
    dtQueryFilter filter;
    std::set<std::tuple<LinkKind, dtPolyRef, dtPolyRef>> linked;
};
} // namespace

void addMovement(const Geometry &geo, const Agent &agent, const CollisionGrid &grid, Mesh &mesh) {
    Movement(geo, agent, grid, mesh).generate();
}
} // namespace h3nav::detail
