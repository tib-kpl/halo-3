#include "bake.hpp"
#include <algorithm>

namespace h3nav {
bool Geometry::forbidden(Vec3 center) const {
    auto inside = [center](const Exclusion &v) { return v.contains(center); };
    for (const auto &zone : turretZones) {
        if (!zone.box.contains(center))
            continue;
        Vec3 delta{center.x - zone.origin.x, center.y - zone.origin.y, center.z - zone.origin.z};
        if (delta.x * delta.x + delta.y * delta.y + delta.z * delta.z > zone.minRange * zone.minRange)
            return true;
    }
    // biped_update applies kill damage outside the union of authored safe boxes.
    return std::any_of(exclusions.begin(), exclusions.end(), inside) ||
           (!safeVolumes.empty() && std::none_of(safeVolumes.begin(), safeVolumes.end(), inside));
}

bool Exclusion::contains(Vec3 p) const {
    // scenario_trigger_volume_test_point applies the inverse of the authored
    // forward/left/up frame. Local origin is the minimum corner of the box.
    const Vec3 left{up.y * forward.z - up.z * forward.y, up.z * forward.x - up.x * forward.z,
                    up.x * forward.y - up.y * forward.x};
    const Vec3 d{p.x - origin.x, p.y - origin.y, p.z - origin.z};
    auto project = [d](Vec3 axis) { return d.x * axis.x + d.y * axis.y + d.z * axis.z; };
    const float x = project(forward), y = project(left), z = project(up);
    return x > 0 && x < extents.x && y > 0 && y < extents.y && z > 0 && z < extents.z;
}
} // namespace h3nav
