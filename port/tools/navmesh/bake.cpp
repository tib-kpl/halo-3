#include "bake_internal.hpp"

#include "DetourAlloc.h"
#include "DetourNavMeshBuilder.h"
#include "Recast.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <unordered_set>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string>

namespace h3nav {
namespace {
using namespace detail;

void require(bool ok, const char *message) {
    if (!ok)
        throw std::runtime_error(message);
}

template <auto Release, class T> auto recastPtr(T *p) {
    if (!p)
        throw std::bad_alloc();
    return std::unique_ptr<T, decltype(Release)>(p, Release);
}

struct Face {
    std::array<std::array<float, 3>, 3> v;
    unsigned char area;
    bool barrier;
};
struct TileInput {
    std::vector<size_t> faces;
    float low = std::numeric_limits<float>::infinity();
    float high = -std::numeric_limits<float>::infinity();
};
struct TileData {
    std::unique_ptr<unsigned char, decltype(&dtFree)> bytes{nullptr, dtFree};
    dtNavMeshCreateParams params{};
    dtTileRef ref = 0;
    std::unique_ptr<rcPolyMesh, decltype(&rcFreePolyMesh)> mesh{nullptr, rcFreePolyMesh};
    std::unique_ptr<rcPolyMeshDetail, decltype(&rcFreePolyMeshDetail)> detail{nullptr,
                                                                              rcFreePolyMeshDetail};
    int size = 0, polygons = 0;
};

rcConfig configuration(const BakeSettings &s, const Agent &agent) {
    for (float n : {agent.height, agent.radius, agent.runSpeed, agent.gravity, agent.jumpVelocity,
                    agent.airAcceleration, s.cellSize, s.cellHeight}) {
        require(std::isfinite(n) && n > 0, "Invalid agent dimensions or grid resolution");
    }
    require(s.tileCells >= 8 && s.tileCells <= 512, "Invalid tile size");
    require(agent.height >= 2 * agent.radius && agent.step >= 0 && agent.step < agent.height &&
                agent.slopeDegrees > 0 && agent.slopeDegrees < 90,
            "Invalid clearance or slope");
    require(agent.height / s.cellHeight <= 255 && agent.radius / s.cellSize < 255,
            "Agent exceeds compact heightfield limits");
    rcConfig cfg{};
    cfg.cs = s.cellSize;
    cfg.ch = s.cellHeight;
    cfg.tileSize = s.tileCells;
    cfg.walkableSlopeAngle = agent.slopeDegrees;
    cfg.walkableHeight = std::max(3, static_cast<int>(std::ceil(agent.height / cfg.ch)));
    cfg.walkableRadius = std::max(1, static_cast<int>(std::floor((agent.radius * 0.80f) / cfg.cs)));
    cfg.walkableClimb = static_cast<int>(std::floor(agent.step / cfg.ch));
    cfg.borderSize = cfg.walkableRadius + 3;
    cfg.width = cfg.height = cfg.tileSize + 2 * cfg.borderSize;
    cfg.minRegionArea = 4;
    cfg.mergeRegionArea = 64;
    cfg.maxSimplificationError = 1.0f;
    cfg.maxEdgeLen = cfg.tileSize / 2;
    cfg.maxVertsPerPoly = DT_VERTS_PER_POLYGON;
    cfg.detailSampleDist = 6 * cfg.cs;
    cfg.detailSampleMaxError = cfg.ch;
    return cfg;
}

void saveSolid(SolidTile &tile, const rcConfig &cfg, const rcHeightfield &hf) {
    tile.base = cfg.bmin[1];
    tile.columns.reserve(cfg.tileSize * cfg.tileSize + 1);
    for (int z = 0; z < cfg.tileSize; ++z) {
        for (int x = 0; x < cfg.tileSize; ++x) {
            tile.columns.push_back(static_cast<uint32_t>(tile.spans.size()));
            int i = (z + cfg.borderSize) * cfg.width + x + cfg.borderSize;
            for (const rcSpan *span = hf.spans[i]; span; span = span->next) {
                tile.spans.emplace_back(static_cast<uint16_t>(span->smin),
                                        static_cast<uint16_t>(span->smax));
            }
        }
    }
    tile.columns.push_back(static_cast<uint32_t>(tile.spans.size()));
}

TileData buildTile(const TileInput &input, const std::vector<Face> &faces, const Geometry &geo,
                   const Agent &agent, TileCoord pos, rcConfig cfg, SolidTile &occupied) {
    rcContext ctx;
    const float width = cfg.tileSize * cfg.cs, border = cfg.borderSize * cfg.cs;
    cfg.bmin[0] = pos.first * width - border;
    cfg.bmin[2] = pos.second * width - border;
    cfg.bmax[0] = (pos.first + 1) * width + border;
    cfg.bmax[2] = (pos.second + 1) * width + border;
    cfg.bmin[1] = (std::floor(input.low / cfg.ch) - 1) * cfg.ch;
    cfg.bmax[1] = (std::ceil(input.high / cfg.ch) + 1) * cfg.ch;
    require((cfg.bmax[1] - cfg.bmin[1]) / cfg.ch < RC_SPAN_MAX_HEIGHT,
            "Tile Z extent exceeds Recast span resolution");
    auto solid = recastPtr<rcFreeHeightField>(rcAllocHeightfield());
    require(rcCreateHeightfield(&ctx, *solid, cfg.width, cfg.height, cfg.bmin, cfg.bmax, cfg.cs, cfg.ch),
            "Creating heightfield failed");
    std::unique_ptr<rcHeightfield, decltype(&rcFreeHeightField)> barriers{nullptr, rcFreeHeightField};
    for (auto i : input.faces) {
        const auto &f = faces[i];
        if (f.barrier) {
            if (!barriers) {
                barriers = recastPtr<rcFreeHeightField>(rcAllocHeightfield());
                require(rcCreateHeightfield(&ctx, *barriers, cfg.width, cfg.height, cfg.bmin, cfg.bmax,
                                            cfg.cs, cfg.ch),
                        "Creating barrier field failed");
            }
            require(rcRasterizeTriangle(&ctx, f.v[0].data(), f.v[1].data(), f.v[2].data(), RC_NULL_AREA,
                                        *barriers, 0),
                    "Rasterizing barrier failed");
        }
        require(rcRasterizeTriangle(&ctx, f.v[0].data(), f.v[1].data(), f.v[2].data(), f.area, *solid,
                                    cfg.walkableClimb),
                "Voxelizing collision failed");
    }
    saveSolid(occupied, cfg, *solid);
    if (occupied.spans.empty())
        return {};
    rcFilterLowHangingWalkableObstacles(&ctx, cfg.walkableClimb, *solid);
    rcFilterLedgeSpans(&ctx, cfg.walkableHeight, cfg.walkableClimb, *solid);
    rcFilterWalkableLowHeightSpans(&ctx, cfg.walkableHeight, *solid);
    // A regular floor can share the same height as a lethal/slip sheet. Recast
    // merges coplanar spans using the higher area ID, so remove overlaps explicitly.
    if (barriers) {
        for (int i = 0; i < cfg.width * cfg.height; ++i) {
            for (auto *b = barriers->spans[i]; b; b = b->next) {
                for (auto *s = solid->spans[i]; s; s = s->next) {
                    if (s->smax + 1 >= b->smin && s->smax <= b->smax + 1)
                        s->area = RC_NULL_AREA;
                }
            }
        }
    }
    auto field = recastPtr<rcFreeCompactHeightfield>(rcAllocCompactHeightfield());
    require(rcBuildCompactHeightfield(&ctx, cfg.walkableHeight, cfg.walkableClimb, *solid, *field),
            "Building compact heightfield failed");
    solid.reset();
    if (!field->spanCount)
        return {};
    if (!geo.exclusions.empty() || !geo.safeVolumes.empty() || !geo.turretZones.empty()) {
        for (int z = 0; z < field->height; ++z) {
            for (int x = 0; x < field->width; ++x) {
                const auto &cell = field->cells[x + z * field->width];
                for (unsigned i = cell.index; i < cell.index + cell.count; ++i) {
                    Vec3 center{field->bmin[0] + (x + .5f) * cfg.cs, -(field->bmin[2] + (z + .5f) * cfg.cs),
                                field->bmin[1] + field->spans[i].y * cfg.ch + agent.height * .5f};
                    if (geo.forbidden(center))
                        field->areas[i] = RC_NULL_AREA;
                }
            }
        }
    }
    require(rcErodeWalkableArea(&ctx, cfg.walkableRadius, *field), "Eroding walkable area failed");
    require(rcBuildDistanceField(&ctx, *field), "Building distance field failed");
    require(rcBuildRegionsMonotone(&ctx, *field, cfg.borderSize, cfg.minRegionArea, cfg.mergeRegionArea),
            "Building walkable regions failed");
    auto contours = recastPtr<rcFreeContourSet>(rcAllocContourSet());
    require(rcBuildContours(&ctx, *field, cfg.maxSimplificationError, cfg.maxEdgeLen, *contours),
            "Extracting walkable contours failed");
    if (!contours->nconts)
        return {};
    auto mesh = recastPtr<rcFreePolyMesh>(rcAllocPolyMesh());
    require(rcBuildPolyMesh(&ctx, *contours, cfg.maxVertsPerPoly, *mesh), "Polygonization failed");
    if (!mesh->npolys)
        return {};
    auto detail = recastPtr<rcFreePolyMeshDetail>(rcAllocPolyMeshDetail());
    require(
        rcBuildPolyMeshDetail(&ctx, *mesh, *field, cfg.detailSampleDist, cfg.detailSampleMaxError, *detail),
        "Generating detail mesh failed");
    std::fill_n(mesh->flags, mesh->npolys, 1);
    std::fill_n(mesh->areas, mesh->npolys, Query::kAreaFoot);

    dtNavMeshCreateParams params{};
    params.vertCount = mesh->nverts;
    params.nvp = mesh->nvp;
    params.polyCount = mesh->npolys;
    params.detailVertsCount = detail->nverts;
    params.detailTriCount = detail->ntris;
    params.walkableHeight = agent.height;
    params.walkableRadius = agent.radius;
    params.walkableClimb = agent.step;
    params.tileX = pos.first;
    params.tileY = pos.second;
    rcVcopy(params.bmin, mesh->bmin);
    rcVcopy(params.bmax, mesh->bmax);
    params.cs = cfg.cs;
    params.ch = cfg.ch;
    params.buildBvTree = true;
    TileData tile;
    tile.polygons = mesh->npolys;
    tile.params = params;
    tile.mesh = std::move(mesh);
    tile.detail = std::move(detail);
    return tile;
}

void finalizeTileBytes(TileData &tile) {
    tile.params.verts = tile.mesh->verts;
    tile.params.polys = tile.mesh->polys;
    tile.params.polyFlags = tile.mesh->flags;
    tile.params.polyAreas = tile.mesh->areas;
    tile.params.detailMeshes = tile.detail->meshes;
    tile.params.detailVerts = tile.detail->verts;
    tile.params.detailTris = tile.detail->tris;
    unsigned char *bytes = nullptr;
    require(dtCreateNavMeshData(&tile.params, &bytes, &tile.size), "Creating Detour tile failed");
    tile.bytes.reset(bytes);
}

// Cross-tile 3D vehicle clearance classifier using the seamless CollisionGrid.
// Evaluates true radial wall/boulder clearance, cliff/drop ground support, overhead ceiling
// clearance, and detail-mesh slope completely free of per-tile boundary seam artifacts.
void classifyVehiclePolygons(std::vector<TileData> &tiles, const CollisionGrid &grid, const Geometry &geo) {
    const auto &s = grid.settings;
    auto divmod = [](int i, int n) -> std::pair<int, int> {
        int q = i / n, r = i % n;
        return r < 0 ? std::make_pair(q - 1, r + n) : std::make_pair(q, r);
    };
    auto columnSupportedAndClear = [&](float hx, float hy, float refZ, float maxDz, float reqOverhead,
                                       float &outOverhead) -> bool {
        if (geo.forbidden({hx, hy, refZ + 0.50f}))
            return false;
        int ix = static_cast<int>(std::floor(hx / s.cellSize));
        int iz = static_cast<int>(std::floor(-hy / s.cellSize));
        auto [tx, cx] = divmod(ix, s.tileCells);
        auto [tz, cz] = divmod(iz, s.tileCells);
        auto it = grid.tiles.find({tx, tz});
        if (it == grid.tiles.end())
            return false;
        const SolidTile &st = it->second;
        int col = cz * s.tileCells + cx;
        float bestGround = std::numeric_limits<float>::infinity();
        float bestDiff = std::numeric_limits<float>::infinity();
        for (auto j = st.columns[col]; j < st.columns[col + 1]; ++j) {
            float top = st.base + st.spans[j].second * s.cellHeight;
            float diff = std::abs(top - refZ);
            if (diff <= maxDz && diff < bestDiff) {
                bestDiff = diff;
                bestGround = top;
            }
        }
        if (!std::isfinite(bestGround))
            return false;
        float clearance = 100.0f;
        const float probeBottom = bestGround + 0.46f;
        for (auto j = st.columns[col]; j < st.columns[col + 1]; ++j) {
            float low = st.base + st.spans[j].first * s.cellHeight;
            float high = st.base + st.spans[j].second * s.cellHeight;
            if (high <= probeBottom)
                continue;
            if (low <= probeBottom)
                return false;
            clearance = std::min(clearance, low - bestGround);
            break;
        }
        if (clearance < reqOverhead)
            return false;
        outOverhead = std::min(outOverhead, clearance);
        return true;
    };

    auto ringClear = [&](Vec3 center, float radius, int dirs, float reqOverhead, float &minOverhead) -> bool {
        const float maxDz = radius * 0.95f + 0.46f;
        for (int d = 0; d < dirs; ++d) {
            float ang = (6.2831853f * static_cast<float>(d)) / static_cast<float>(dirs);
            float px = center.x + std::cos(ang) * radius;
            float py = center.y + std::sin(ang) * radius;
            if (!columnSupportedAndClear(px, py, center.z, maxDz, reqOverhead, minOverhead))
                return false;
        }
        return true;
    };

    auto pointTier = [&](Vec3 pt, float avgNz) -> unsigned char {
        float minOverhead = 100.0f;
        if (!columnSupportedAndClear(pt.x, pt.y, pt.z, 0.48f, 1.05f, minOverhead))
            return Query::kAreaFoot;
        if (!ringClear(pt, 0.42f, 8, 1.05f, minOverhead) ||
            !ringClear(pt, 0.78f, 12, 1.05f, minOverhead))
            return Query::kAreaFoot;
        unsigned char best = Query::kAreaVehicle;
        if (avgNz >= 0.76f && ringClear(pt, 1.22f, 12, 1.12f, minOverhead)) {
            best = Query::kAreaVehicleWide;
            if (avgNz >= 0.79f && ringClear(pt, 1.85f, 16, 1.50f, minOverhead))
                best = Query::kAreaVehicleHeavy;
        }
        return best;
    };

    for (auto &t : tiles) {
        auto &mesh = *t.mesh;
        const auto &detail = *t.detail;
        for (int pi = 0; pi < mesh.npolys; ++pi) {
            const unsigned short *p = &mesh.polys[pi * mesh.nvp * 2];
            int nv = 0;
            Vec3 polyVerts[DT_VERTS_PER_POLYGON]{};
            Vec3 center{};
            for (int j = 0; j < mesh.nvp && p[j] != RC_MESH_NULL_IDX; ++j) {
                const unsigned short *v = &mesh.verts[p[j] * 3];
                float dx = mesh.bmin[0] + v[0] * mesh.cs;
                float dy = mesh.bmin[1] + v[1] * mesh.ch;
                float dz = mesh.bmin[2] + v[2] * mesh.cs;
                Vec3 hv{dx, -dz, dy};
                polyVerts[nv++] = hv;
                center.x += hv.x;
                center.y += hv.y;
                center.z += hv.z;
            }
            if (nv < 3)
                continue;
            center.x /= nv;
            center.y /= nv;
            center.z /= nv;

            // Area-weighted detail-mesh polygon slope check (ignores micro curb bevels while rejecting stairs/cliffs).
            float weightedNz = 0.0f;
            float totalArea = 0.0f;
            const unsigned int *dm = &detail.meshes[pi * 4];
            const unsigned int bverts = dm[0], btris = dm[2], ntris = dm[3];
            auto detailVert = [&](unsigned char idx) -> Vec3 {
                if (idx < nv)
                    return polyVerts[idx];
                const float *dv = &detail.verts[(bverts + idx - nv) * 3];
                return halo(dv);
            };
            for (unsigned int ti = 0; ti < ntris; ++ti) {
                const unsigned char *tr = &detail.tris[(btris + ti) * 4];
                Vec3 a = detailVert(tr[0]), b = detailVert(tr[1]), c = detailVert(tr[2]);
                float e1x = b.x - a.x, e1y = b.y - a.y, e1z = b.z - a.z;
                float e2x = c.x - a.x, e2y = c.y - a.y, e2z = c.z - a.z;
                float nx = e1y * e2z - e1z * e2y;
                float ny = e1z * e2x - e1x * e2z;
                float nz = e1x * e2y - e1y * e2x;
                float doubleArea = std::sqrt(nx * nx + ny * ny + nz * nz);
                if (doubleArea > 1e-4f) {
                    weightedNz += std::abs(nz);
                    totalArea += doubleArea;
                }
            }
            const float avgNz = totalArea > 1e-4f ? (weightedNz / totalArea) : 1.0f;
            if (avgNz < 0.73f)
                continue;

            // Evaluate corridor clearance at the centroid and along open portal midpoints so diagonally
            // triangulated roads or canyon-edge polygons aren't penalized for touching one wall.
            unsigned char bestArea = pointTier(center, avgNz);
            if (bestArea < Query::kAreaVehicleHeavy) {
                for (int j = 0; j < nv && bestArea < Query::kAreaVehicleHeavy; ++j) {
                    if (p[mesh.nvp + j] == RC_MESH_NULL_IDX)
                        continue;
                    const Vec3 &va = polyVerts[j];
                    const Vec3 &vb = polyVerts[(j + 1) % nv];
                    if (std::hypot(va.x - vb.x, va.y - vb.y) < 0.90f)
                        continue;
                    Vec3 mid{0.5f * (va.x + vb.x), 0.5f * (va.y + vb.y), 0.5f * (va.z + vb.z)};
                    for (float w : {0.55f, 0.80f}) {
                        Vec3 cand{center.x * (1.f - w) + mid.x * w,
                                  center.y * (1.f - w) + mid.y * w,
                                  center.z * (1.f - w) + mid.z * w};
                        bestArea = std::max(bestArea, pointTier(cand, avgNz));
                        if (bestArea == Query::kAreaVehicleHeavy)
                            break;
                    }
                }
            }
            mesh.areas[pi] = bestArea;
        }
    }
}
// Keep weak components touching gameplay markers or authored transit. A one-way
// drop onto the arena keeps its takeoff perch; the action's direction is unchanged.
std::unordered_set<dtPolyRef> anchoredPolygons(const Mesh &cooked, const std::vector<Marker> &markers,
                                               const Geometry &geo) {
    const Query search(cooked);
    std::vector<dtPolyRef> pending;
    std::unordered_set<dtPolyRef> used;
    auto visit = [&](dtPolyRef p) {
        if (p && used.insert(p).second)
            pending.push_back(p);
    };
    for (auto &m : markers)
        visit(search.snap(m.position, 1.5f).ref);
    for (auto &t : geo.teleporters) {
        visit(search.snap(t.start, 1.5f).ref);
        visit(search.snap(t.end, 1.5f).ref);
    }
    for (auto &l : geo.launchers)
        visit(search.snap(l.primary.origin, 1.5f).ref);
    std::unordered_multimap<dtPolyRef, dtPolyRef> actions;
    for (auto &l : cooked.links) {
        actions.emplace(l.from, l.to);
        actions.emplace(l.to, l.from);
    }
    while (!pending.empty()) {
        auto p = pending.back();
        pending.pop_back();
        const dtMeshTile *tile;
        const dtPoly *poly;
        cooked.nav->getTileAndPolyByRefUnsafe(p, &tile, &poly);
        for (unsigned i = poly->firstLink; i != DT_NULL_LINK; i = tile->links[i].next)
            visit(tile->links[i].ref);
        auto [begin, end] = actions.equal_range(p);
        for (auto i = begin; i != end; ++i)
            visit(i->second);
    }
    return used;
}

// Repack original Recast detail triangles and neighbors before handing the
// subset back to Detour, which regenerates its portal links and spatial index.
void compact(TileData &t, const std::vector<unsigned short> &polys, int count) {
    auto &mesh = *t.mesh;
    auto &detail = *t.detail;
    std::vector<unsigned short> verts(mesh.nverts, RC_MESH_NULL_IDX);
    int vertexCount = 0, triCount = 0;
    std::vector<unsigned short> vertexCoords;
    for (int i = 0; i < mesh.npolys; ++i) {
        int index = polys[i];
        if (index == RC_MESH_NULL_IDX)
            continue;
        auto *p = mesh.polys + i * mesh.nvp * 2;
        auto *dst = mesh.polys + index * mesh.nvp * 2;
        std::memmove(dst, p, mesh.nvp * 2 * sizeof(*p));
        mesh.areas[index] = mesh.areas[i];
        mesh.flags[index] = mesh.flags[i];
        for (int e = 0; e < mesh.nvp && dst[e] != RC_MESH_NULL_IDX; ++e) {
            auto &mapped = verts[dst[e]];
            if (mapped == RC_MESH_NULL_IDX) {
                auto *v = mesh.verts + 3 * dst[e];
                mapped = static_cast<unsigned short>(vertexCount++);
                vertexCoords.insert(vertexCoords.end(), v, v + 3);
            }
            dst[e] = mapped;
            auto &neighbor = dst[e + mesh.nvp];
            if (!(neighbor & 0x8000))
                neighbor = polys[neighbor];
        }
        auto *d = detail.meshes + 4 * index;
        std::memmove(d, detail.meshes + i * 4, 4 * sizeof(*d));
        std::memmove(detail.tris + triCount * 4, detail.tris + d[2] * 4, d[3] * 4);
        d[2] = triCount;
        triCount += d[3];
    }
    auto subset = t.params;
    subset.vertCount = vertexCount;
    subset.verts = vertexCoords.data();
    subset.polyCount = count;
    subset.detailTriCount = triCount;
    unsigned char *bytes = nullptr;
    require(dtCreateNavMeshData(&subset, &bytes, &t.size), "Building anchored tile failed");
    t.bytes.reset(bytes);
}

void prune(std::vector<TileData> &tiles, Mesh &cooked, const std::vector<Marker> &markers,
           const Geometry &geo) {
    auto kept = anchoredPolygons(cooked, markers, geo);
    // Preserve the failed fixture for the validator if all anchors miss the mesh.
    if (kept.empty())
        return;
    Mesh result;
    result.nav.reset(dtAllocNavMesh());
    require(result.nav && dtStatusSucceed(result.nav->init(cooked.nav->getParams())),
            "Creating anchored navmesh failed");
    std::unordered_map<dtPolyRef, dtPolyRef> relocated;
    for (auto &t : tiles) {
        int count = 0;
        std::vector<unsigned short> indices(t.polygons, RC_MESH_NULL_IDX);
        for (int i = 0; i < t.polygons; ++i) {
            if (kept.count(t.ref | i)) {
                indices[i] = static_cast<unsigned short>(count++);
                relocated.emplace(t.ref | i, t.ref | indices[i]);
            }
        }
        if (!count)
            continue;
        compact(t, indices, count);
        require(
            dtStatusSucceed(result.nav->addTile(t.bytes.get(), t.size, DT_TILE_FREE_DATA, t.ref, nullptr)),
            "Installing anchored tile failed");
        t.bytes.release();
    }
    for (auto link : cooked.links) {
        auto from = relocated.find(link.from);
        if (from == relocated.end())
            continue;
        link.from = from->second;
        link.to = relocated.at(link.to);
        result.links.push_back(link);
    }
    cooked = std::move(result);
}

} // namespace

void bake(const Geometry &geo, const Agent &agent, Mesh &out, const BakeSettings &settings) {
    rcConfig cfg = configuration(settings, agent);
    const float tileWidth = cfg.tileSize * cfg.cs, border = cfg.borderSize * cfg.cs;
    // Clip work to the authored safe volume union. Decorative scenery can be
    // kilometres away. The horizontal grid stays fixed when a Forge object moves.
    const bool anchored = !out.markers.empty();
    const bool bounded = anchored || !geo.safeVolumes.empty();
    const float inf = std::numeric_limits<float>::infinity();
    float lower[3] = {inf, inf, inf}, upper[3] = {-inf, -inf, -inf};
    auto anchor = [&](Vec3 v) {
        auto p = detour(v);
        rcVmin(lower, p.data());
        rcVmax(upper, p.data());
    };
    float margin = agent.height + border;
    if (!geo.safeVolumes.empty()) {
        for (const auto &box : geo.safeVolumes) {
            Vec3 f = box.forward, u = box.up;
            Vec3 l{u.y * f.z - u.z * f.y, u.z * f.x - u.x * f.z, u.x * f.y - u.y * f.x};
            for (int corner = 0; corner < 8; ++corner) {
                float x = (corner & 1) ? box.extents.x : 0;
                float y = (corner & 2) ? box.extents.y : 0;
                float z = (corner & 4) ? box.extents.z : 0;
                anchor({box.origin.x + f.x * x + l.x * y + u.x * z,
                        box.origin.y + f.y * x + l.y * y + u.y * z,
                        box.origin.z + f.z * x + l.z * y + u.z * z});
            }
        }
    } else if (anchored) {
        margin = 2 * tileWidth;
        for (auto &m : out.markers)
            anchor(m.position);
        for (auto &t : geo.teleporters) {
            anchor(t.start);
            anchor(t.end);
        }
        for (auto &l : geo.launchers) {
            anchor(l.primary.origin);
            for (auto p : l.primary.trace)
                anchor(p);
        }
    }
    for (int d = 0; d < 3; ++d) {
        lower[d] -= margin;
        upper[d] += margin;
    }
    std::vector<Face> faces;
    std::map<TileCoord, TileInput> input;
    rcContext ctx;
    faces.reserve(geo.triangles.size() + geo.barriers.size());
    auto insert = [&](const Triangle &tri, bool barrierFace) {
        Face f{{detour(tri[0]), detour(tri[1]), detour(tri[2])}, RC_NULL_AREA, barrierFace};
        float lo[3], hi[3];
        rcVcopy(lo, f.v[0].data());
        rcVcopy(hi, lo);
        for (auto &v : f.v) {
            for (float n : v)
                require(std::isfinite(n) && std::abs(n) < 1e6f, "Invalid collision vertex");
            rcVmin(lo, v.data());
            rcVmax(hi, v.data());
        }
        if (bounded) {
            for (int d = 0; d < 3; ++d) {
                lo[d] = std::max(lo[d], lower[d]);
                hi[d] = std::min(hi[d], upper[d]);
                if (lo[d] > hi[d])
                    return;
            }
        }
        constexpr int triangle[3] = {0, 1, 2};
        if (!barrierFace)
            rcMarkWalkableTriangles(&ctx, agent.slopeDegrees, f.v[0].data(), 3, triangle, 1, &f.area);
        auto tile = [tileWidth](float p) { return static_cast<int>(std::floor(p / tileWidth)); };
        int xmin = tile(lo[0] - border), xmax = tile(hi[0] + border);
        int zmin = tile(lo[2] - border), zmax = tile(hi[2] + border);
        require((static_cast<long long>(xmax) - xmin + 1) * (zmax - zmin + 1) < 65536,
                "Single collision face exceeds tile budget");
        for (int z = zmin; z <= zmax; ++z) {
            for (int x = xmin; x <= xmax; ++x) {
                auto &bin = input[{x, z}];
                bin.faces.push_back(faces.size());
                bin.low = std::min(bin.low, lo[1]);
                bin.high = std::max(bin.high, hi[1]);
            }
        }
        faces.push_back(f);
    };
    for (auto &tri : geo.triangles)
        insert(tri, false);
    for (auto &tri : geo.barriers)
        insert(tri, true);
    CollisionGrid grid{{}, settings};
    std::vector<TileData> tiles;
    int maxPolys = 1;
    for (auto &[pos, bin] : input) {
        auto &solid = grid.tiles[pos];
        TileData t = buildTile(bin, faces, geo, agent, pos, cfg, solid);
        if (solid.spans.empty())
            grid.tiles.erase(pos);
        if (!t.mesh || !t.polygons)
            continue;
        maxPolys = std::max(maxPolys, t.polygons);
        tiles.push_back(std::move(t));
    }
    require(!tiles.empty(), "No walkable polygons survived voxelization");
    classifyVehiclePolygons(tiles, grid, geo);
    for (auto &t : tiles)
        finalizeTileBytes(t);
    dtNavMeshParams params{};
    params.tileWidth = params.tileHeight = tileWidth;
    params.maxTiles = static_cast<int>(tiles.size());
    params.maxPolys = maxPolys;
    Mesh result;
    result.nav.reset(dtAllocNavMesh());
    require(result.nav && dtStatusSucceed(result.nav->init(&params)),
            "Initializing tiled Detour mesh failed");
    for (auto &t : tiles) {
        require(dtStatusSucceed(result.nav->addTile(t.bytes.get(), t.size, DT_TILE_FREE_DATA, 0, &t.ref)),
                "Installing Detour tile failed");
        t.bytes.release();
    }
    addMovement(geo, agent, grid, result);
    if (anchored)
        prune(tiles, result, out.markers, geo);
    out.nav.swap(result.nav);
    out.links.swap(result.links);
}
} // namespace h3nav
