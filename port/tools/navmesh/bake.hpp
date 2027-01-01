#pragma once

#include "navmesh.h"
#include <array>
#include <vector>

namespace h3nav {
using Triangle = std::array<Vec3, 3>;
struct Teleport {
    Vec3 start, end;
};
struct LaunchPath {
    Vec3 origin, exit, velocity; // World units, seconds, Z up.
    std::vector<Vec3> trace;
};
struct Launcher {
    LaunchPath primary;
    std::vector<LaunchPath> alternatives; // Same authored field, different resting entry points.
};
struct Exclusion {
    Vec3 origin, forward, up, extents;
    bool contains(Vec3 point) const;
};
struct TurretZone {
    Exclusion box;
    Vec3 origin;
    float minRange;
};
struct Agent {
    float radius, height, step, slopeDegrees, jumpVelocity, runSpeed, gravity;
    float airAcceleration = 1.05f;
};
struct Geometry {
    std::vector<Triangle> triangles;   // Counterclockwise as seen from the solid's exterior.
    std::vector<Teleport> teleporters; // Directed. Emit both entries for two-way pads.
    std::vector<Launcher> launchers;
    std::vector<Triangle> barriers; // Structure design sheets forbidden to bipeds.
    std::vector<Exclusion> exclusions, safeVolumes;
    std::vector<TurretZone> turretZones;
    bool forbidden(Vec3 center) const;
};
struct BakeSettings {
    float cellSize = 0.07f, cellHeight = 0.025f;
    int tileCells = 128;
};
// Throws std::runtime_error on malformed input, exhausted Detour limits, or build failure.
void bake(const Geometry &, const Agent &, Mesh &, const BakeSettings & = {});
} // namespace h3nav
