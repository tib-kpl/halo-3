#include "navmesh.h"
#include <algorithm>
#include <array>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <map>
#include <stdexcept>

using namespace h3nav;
namespace {
void dump(const Mesh &mesh, const std::filesystem::path &prefix) {
    std::ofstream faces(prefix.string() + ".faces", std::ios::binary), marks(prefix.string() + ".points");
    faces.exceptions(std::ios::failbit | std::ios::badbit);
    marks.exceptions(std::ios::failbit | std::ios::badbit);
    const dtNavMesh &nav = *mesh.nav;
    for (int i = 0; i < nav.getMaxTiles(); ++i) {
        auto *t = nav.getTile(i);
        if (!t->header)
            continue;
        for (int j = 0; j < t->header->polyCount; ++j) {
            const auto &p = t->polys[j];
            const auto &d = t->detailMeshes[j];
            for (int k = 0; k < d.triCount; ++k) {
                auto tri = t->detailTris + (d.triBase + k) * 4;
                for (int v = 0; v < 3; ++v) {
                    int n = tri[v];
                    auto world =
                        halo(n < p.vertCount ? t->verts + 3 * p.verts[n]
                                             : t->detailVerts + 3 * (d.vertBase + n - p.vertCount));
                    faces.write(reinterpret_cast<char *>(&world), sizeof(world));
                }
            }
        }
    }
    auto pos = [&](Vec3 p) { marks << ' ' << p.x << ' ' << p.y << ' ' << p.z; };
    for (auto &m : mesh.markers) {
        marks << m.kind;
        pos(m.position);
        marks << '\n';
    }
    for (auto &l : mesh.links) {
        static const char *kinds[] = {"teleport", "lift", "jump", "drop"};
        marks << kinds[unsigned(l.kind)];
        pos(l.start);
        pos(l.end);
        marks << '\n';
    }
}
struct Pairs {
    uint64_t reached = 0, total = 0;
};
void printPair(const char *key, const Pairs &p) {
    std::cout << ",\"" << key << "\":[" << p.reached << ',' << p.total << ']';
}
bool validate(const std::filesystem::path &file, const std::filesystem::path &directory, bool allPaths) {
    Mesh mesh = load(file.string());
    Query query(mesh);
    if (!directory.empty())
        dump(mesh, directory / file.stem());
    const dtNavMesh &nav = *mesh.nav;
    int tiles = 0;
    for (int i = 0; i < nav.getMaxTiles(); ++i)
        if (nav.getTile(i)->header)
            ++tiles;
    std::array<int, 4> links{};
    for (auto &l : mesh.links)
        ++links.at(unsigned(l.kind));
    std::vector<Snap> snaps;
    std::vector<size_t> missed;
    std::map<std::string, int> counts;
    int spawns = 0, snapped = 0;
    for (auto &m : mesh.markers) {
        // The only accepted labels come from scenario classification.
        if (m.kind != "spawn" && m.kind != "objective" && m.kind != "equipment" && m.kind != "weapon")
            throw std::runtime_error("unknown marker kind");
        ++counts[m.kind];
        auto s = query.snap(m.position, 1.5f);
        if (!s.ref)
            missed.push_back(snaps.size());
        snaps.push_back(s);
        if (m.kind == "spawn") {
            ++spawns;
            if (s.ref)
                ++snapped;
        }
    }
    Pairs all, spawn, items, objectives;
    std::vector<std::array<size_t, 3>> failures;
    std::vector<int> incoming(snaps.size());
    int traced = 0;
    // One flood per distinct source checks all ordered pairs without repeating A*
    // for every target. Also build an actual funnel path per reachable source.
    std::map<dtPolyRef, std::vector<size_t>> sources;
    for (size_t i = 0; i < snaps.size(); ++i)
        sources[snaps[i].ref].push_back(i);
    for (auto &[ref, group] : sources) {
        auto visited = query.reachable(ref);
        for (auto i : group) {
            size_t unreachable = 0, firstFailed = snaps.size();
            size_t farthest = snaps.size();
            float far = -1;
            for (size_t j = 0; j < snaps.size(); ++j) {
                if (i == j)
                    continue;
                bool ok = snaps[j].ref && visited[query.index(snaps[j].ref)];
                ++all.total;
                all.reached += ok;
                if (mesh.markers[i].kind == "spawn") {
                    const auto &kind = mesh.markers[j].kind;
                    Pairs &p = kind == "spawn" ? spawn : kind == "objective" ? objectives : items;
                    ++p.total;
                    p.reached += ok;
                    incoming[j] += ok;
                    if (!ok) {
                        ++unreachable;
                        firstFailed = std::min(j, firstFailed);
                    }
                }
                if (ok && allPaths) {
                    if (query.path(snaps[i], snaps[j]).empty())
                        throw std::runtime_error("reachable pair has no path");
                    ++traced;
                } else if (ok && i == group.front()) {
                    auto a = snaps[i].position, b = snaps[j].position;
                    float d =
                        (a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y) + (a.z - b.z) * (a.z - b.z);
                    if (d > far) {
                        far = d;
                        farthest = j;
                    }
                }
            }
            if (unreachable)
                failures.push_back({i, unreachable, firstFailed});
            if (farthest != snaps.size()) {
                if (query.path(snaps[i], snaps[farthest]).empty())
                    throw std::runtime_error("reachable pair has no path");
                ++traced;
            }
        }
    }
    std::cout << "{\"map\":" << std::quoted(file.stem().string())
              << ",\"polygons\":" << query.polygonCount() << ",\"tiles\":" << tiles << ",\"links\":["
              << links[0] << ',' << links[1] << ',' << links[2] << ',' << links[3] << "],\"spawns\":["
              << snapped << ',' << spawns << "],\"objectives\":" << counts["objective"]
              << ",\"weapons\":" << counts["weapon"] << ",\"equipment\":" << counts["equipment"]
              << ",\"paths\":" << traced;
    printPair("spawn_pairs", spawn);
    printPair("objective_pairs", objectives);
    printPair("item_pairs", items);
    printPair("all_pairs", all);
    std::cout << ",\"missed\":[";
    for (size_t k = 0; k < missed.size(); ++k)
        std::cout << (k ? "," : "") << missed[k];
    std::cout << "],\"spawn_failures\":[";
    for (size_t k = 0; k < failures.size(); ++k) {
        auto [src, n, dst] = failures[k];
        std::cout << (k ? "," : "") << '[' << src << ',' << n << ',' << dst << ']';
    }
    std::cout << "],\"reachable_from_spawns\":[";
    for (size_t i = 0; i < incoming.size(); ++i)
        std::cout << (i ? "," : "") << incoming[i];
    std::cout << "]}\n";
    return spawns > 0 && missed.empty() && all.reached == all.total;
}
} // namespace
int main(int argc, char **argv) {
    int arg = 1, errors = 0;
    std::filesystem::path dumpDir;
    bool strict = false, allPaths = false;
    while (arg < argc) {
        std::string option = argv[arg];
        if (option == "--strict") {
            strict = true;
            ++arg;
        } else if (option == "--all-paths") {
            allPaths = true;
            ++arg;
        } else if (option == "--dump" && arg + 1 < argc) {
            dumpDir = argv[arg + 1];
            std::filesystem::create_directories(dumpDir);
            arg += 2;
        } else
            break;
    }
    if (arg == argc) {
        std::cerr << "usage: navmesh_validate [--strict] [--all-paths] [--dump directory] map.nav ...\n";
        return 2;
    }
    for (; arg < argc; ++arg)
        try {
            if (!validate(argv[arg], dumpDir, allPaths) && strict)
                ++errors;
        } catch (const std::exception &e) {
            std::cerr << argv[arg] << ": " << e.what() << '\n';
            ++errors;
        }
    return errors ? 1 : 0;
}
