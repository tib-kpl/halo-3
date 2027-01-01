#include "bake.hpp"
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>

using namespace h3nav;
namespace {
void check(bool result, const char *msg) {
    if (!result)
        throw std::runtime_error(msg);
}
void floor(Geometry &geo, float x, float z, float length, float width) {
    Vec3 a{x, 0, z}, b{x + length, 0, z}, c{x + length, width, z}, d{x, width, z};
    geo.triangles.push_back({a, b, c});
    geo.triangles.push_back({a, c, d});
}
} // namespace
int main() try {
    Geometry g;
    floor(g, -4, 0, 20, 4); // crosses multiple Detour tile borders including x=0
    floor(g, 40, 0, 4, 4);  // long-distance, one-way teleporter
    floor(g, 80, 0, 4, 4);  // isolated
    floor(g, -4, 3, 20, 4); // overlapping upper deck
    g.teleporters.push_back({{8, 2, 0}, {42, 2, 0}});
    Agent agent{.175f, .725f, .12f, 50, 3.08f, 2.25f, 4.1712594f};
    Mesh baked;
    bake(g, agent, baked);
    baked.markers.push_back({"spawn", {0, 2, 0}, "player_starting_locations[0]"});
    const std::string file = "fixture.nav";
    save(baked, file);
    auto mesh = load(file);
    Query q(mesh);
    auto start = q.snap({-2, 2, .1f}, 1.5f), lower = q.snap({12, 2, 0}, 1.5f);
    auto upper = q.snap({12, 2, 3}, 1.5f), pad = q.snap({42, 2, 0}, 1.5f);
    auto island = q.snap({82, 2, 0}, 1.5f);
    check(mesh.markers.size() == 1 && mesh.markers[0].source == "player_starting_locations[0]",
          "marker round trip");
    check(start.ref && lower.ref && upper.ref && pad.ref && island.ref, "floor snap");
    check(lower.ref != upper.ref && upper.position.z - lower.position.z > 2.9f, "stacked deck snap");
    check(!q.snap({40, 2, 9}, 1.5f).ref, "Euclidean snap limit");
    check(q.path(start, lower).size() >= 2, "cross-tile walking corridor");
    check(q.path(pad, start).empty() && q.path(start, island).empty(), "directed reachability");
    check(q.path(start, pad, .9f).empty(), "vehicle used a teleporter");
    check(q.path(start, lower, 100.f).empty(), "vehicle crossed a narrow portal");
    check(!q.path(start, lower, .9f).empty(), "vehicle lost wide walking corridor");
    auto route = q.path(start, pad);
    int portals = 0;
    for (auto &wp : route)
        if (wp.link >= 0 && mesh.links[wp.link].kind == LinkKind::Teleport)
            ++portals;
    check(portals == 1, "straight path omitted teleporter action");
    auto visit = q.reachable(start.ref);
    check(visit[q.index(pad.ref)] && !visit[q.index(island.ref)], "reachability graph");
    std::filesystem::resize_file(file, 40);
    bool refused = false;
    try {
        load(file);
    } catch (const std::exception &) {
        refused = true;
    }
    std::filesystem::remove(file);
    check(refused, "truncated tile set accepted");
    Geometry ledge;
    floor(ledge, 0, 0, 4, 4);
    floor(ledge, 4.65f, .45f, 4, 4);
    Mesh jumping;
    bake(ledge, agent, jumping);
    Query movement(jumping);
    auto a = movement.snap({2, 2, 0}, .3f);
    auto b = movement.snap({6, 2, .45f}, .3f);
    check(!movement.path(a, b).empty(), "reachable jump-up disconnected");
    Exclusion tilted{{0, 0, 0}, {.7071068f, 0, .7071068f}, {-.7071068f, 0, .7071068f}, {3, 2, 1}};
    check(tilted.contains({.5f, 1, 1}) && !tilted.contains({1.5f, 1, .1f}), "tilted kill trigger");
    return 0;
} catch (const std::exception &e) {
    std::cerr << e.what() << '\n';
    return 1;
}
