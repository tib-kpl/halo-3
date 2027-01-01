#pragma once

#include "bake.hpp"
#include <cstdint>
#include <map>
#include <utility>

namespace h3nav::detail {
using TileCoord = std::pair<int, int>;
struct SolidTile {
    float base;
    std::vector<uint32_t> columns;
    std::vector<std::pair<uint16_t, uint16_t>> spans;
};
struct CollisionGrid {
    std::map<TileCoord, SolidTile> tiles;
    BakeSettings settings;
};
void addMovement(const Geometry &, const Agent &, const CollisionGrid &, Mesh &);
} // namespace h3nav::detail
