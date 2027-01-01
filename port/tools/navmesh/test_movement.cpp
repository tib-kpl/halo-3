#include "bake.hpp"
#include <algorithm>
#include <iostream>
#include <stdexcept>

using namespace h3nav;
namespace {
const Agent spartan{.175f, .725f, .12f, 50, 3.08f, 2.25f, 4.1712594f};

void check(bool result, const char *message) {
    if (!result)
        throw std::runtime_error(message);
}
void quad(std::vector<Triangle> &tris, Vec3 a, Vec3 b, Vec3 c, Vec3 d) {
    tris.push_back({a, b, c});
    tris.push_back({a, c, d});
}
void platform(Geometry &g, float left, float right, float z) {
    quad(g.triangles, {left, -1, z}, {right, -1, z}, {right, 1, z}, {left, 1, z});
}
bool has(const Mesh &mesh, LinkKind kind) {
    return std::any_of(mesh.links.begin(), mesh.links.end(), [=](const Link &l) { return l.kind == kind; });
}
} // namespace
int main() try {
    Geometry g;
    platform(g, -5, -.6f, 0);
    platform(g, 0, 4, .55f);
    Mesh mesh;
    bake(g, spartan, mesh);
    check(has(mesh, LinkKind::Jump), "reachable raised ledge has no jump");
    check(has(mesh, LinkKind::Drop), "lower ledge has no drop");
    quad(g.triangles, {-.45f, -5, -1}, {-.45f, 5, -1}, {-.45f, 5, 3}, {-.45f, -5, 3});
    bake(g, spartan, mesh);
    check(mesh.links.empty(), "capsule passed through a wall during a ledge traversal");

    Geometry launcher;
    platform(launcher, -2, 1, 0);
    platform(launcher, 7, 12, 0);
    launcher.launchers.push_back({{{0, 0, .05f}, {0, 0, .05f}, {4, 0, 5}, {}}, {}});
    bake(launcher, spartan, mesh);
    check(mesh.links.size() == 1 && has(mesh, LinkKind::Lift), "ballistic lift missed its landing");
    check(mesh.links[0].end.x > 9 && mesh.links[0].end.x < 10, "incorrect time of flight");
    quad(launcher.triangles, {5, -4, -1}, {5, 4, -1}, {5, 4, 5}, {5, -4, 5});
    bake(launcher, spartan, mesh);
    check(!has(mesh, LinkKind::Lift), "launcher crossed a solid obstruction");

    Geometry filtered;
    platform(filtered, -2, 2, 0);
    platform(filtered, 4, 6, 0);
    platform(filtered, -2, 2, 8);
    // A lethal sheet sharing the exact same vertices as a regular floor.
    quad(filtered.barriers, {4, -1, 0}, {6, -1, 0}, {6, 1, 0}, {4, 1, 0});
    mesh.markers = {{"spawn", {0, 0, 0}, "fixture"}};
    bake(filtered, spartan, mesh);
    Query search(mesh);
    check(search.snap({0, 0, 0}, .2f).ref, "anchored floor missing after repacking");
    check(!search.snap({5, 0, 0}, .2f).ref, "coplanar lethal sheet became a floor");
    check(!search.snap({0, 0, 8}, .2f).ref, "unreachable overhead component survived pruning");
    return 0;
} catch (const std::exception &e) {
    std::cerr << e.what() << '\n';
    return 1;
}
