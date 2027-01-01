#ifndef AI_PATHFINDING_SECTOR_TYPES_H
#define AI_PATHFINDING_SECTOR_TYPES_H

#include "memory/data_types.h"

enum e_pathfinding_sector_flags
{
    _sector_flag_walkable_bit = 0,
    _sector_flag_breakable_bit = 1,
    _sector_flag_floor_bit = 4,
    _sector_flag_ceiling_bit = 5,
    _sector_flag_wall_plus_y_bit = 6,
    _sector_flag_wall_minus_y_bit = 7,
    _sector_flag_wall_plus_x_bit = 8,
    _sector_flag_wall_minus_x_bit = 9,
    _sector_flag_mobile_bit = 12,
    _sector_flag_special_walkable_bit = 15,

    _sector_flag_walkable = 1 << _sector_flag_walkable_bit,
    _sector_flag_breakable = 1 << _sector_flag_breakable_bit,
    _sector_flag_floor = 1 << _sector_flag_floor_bit,
    _sector_flag_ceiling = 1 << _sector_flag_ceiling_bit,
    _sector_flag_wall_plus_y = 1 << _sector_flag_wall_plus_y_bit,
    _sector_flag_wall_minus_y = 1 << _sector_flag_wall_minus_y_bit,
    _sector_flag_wall_plus_x = 1 << _sector_flag_wall_plus_x_bit,
    _sector_flag_wall_minus_x = 1 << _sector_flag_wall_minus_x_bit,
    _sector_flag_wall_mask =
        _sector_flag_wall_plus_y | _sector_flag_wall_minus_y | _sector_flag_wall_plus_x | _sector_flag_wall_minus_x,
    _sector_flag_orientation_mask = _sector_flag_floor | _sector_flag_ceiling | _sector_flag_wall_mask,
    _sector_flag_mobile = 1 << _sector_flag_mobile_bit,
    _sector_flag_special_walkable = 1 << _sector_flag_special_walkable_bit
};

// A pathfinding sector entry: flags plus head indices into the hint and link lists.
struct pathfinding_sector
{
    short flags;
    short first_hint_index;
    long first_link_index;
};

#endif // AI_PATHFINDING_SECTOR_TYPES_H
