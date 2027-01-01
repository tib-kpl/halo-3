#ifndef AI_FIRING_POSITION_DEFINITION_H
#define AI_FIRING_POSITION_DEFINITION_H

#include <stddef.h>

#include "ai/ai_point3d.h"
#include "ai/sector_ref.h"

enum e_firing_position_flags
{
    _firing_position_flag_open_bit = 0,
    _firing_position_flag_partial_bit = 1,
    _firing_position_flag_closed_bit = 2,
    _firing_position_flag_mobile_bit = 3,
    _firing_position_flag_wall_lean_bit = 4,
    _firing_position_flag_perch_bit = 5,
    _firing_position_flag_ground_point_bit = 6,
    _firing_position_flag_dynamic_cover_point_bit = 7,

    _firing_position_flag_open = 1 << _firing_position_flag_open_bit,
    _firing_position_flag_partial = 1 << _firing_position_flag_partial_bit,
    _firing_position_flag_closed = 1 << _firing_position_flag_closed_bit,
    _firing_position_flag_mobile = 1 << _firing_position_flag_mobile_bit,
    _firing_position_flag_wall_lean = 1 << _firing_position_flag_wall_lean_bit,
    _firing_position_flag_perch = 1 << _firing_position_flag_perch_bit,
    _firing_position_flag_ground_point = 1 << _firing_position_flag_ground_point_bit,
    _firing_position_flag_dynamic_cover_point = 1 << _firing_position_flag_dynamic_cover_point_bit
};

// Firing-position tag entry.
// reads flags +0x10, the normal +0x1c and point.reference_frame().
struct firing_position_definition
{
    union
    {
        c_ai_point3d point;
        struct
        {
            real_point3d position;
            short attachment_index;
            short structure_bsp_index;
        };
    };
    short flags;
    union
    {
        unsigned short cornering_flags;
        short unknown;
    };
    union
    {
        short area;
        short area_index;
    };
    union
    {
        short cluster;
        short cluster_index;
    };
    union
    {
        c_sector_ref sector;
        c_sector_ref sector_ref;
    };
    real_euler_angles2d normal;
    float facing;
};

static_assert(sizeof(firing_position_definition) == 0x28, "firing_position_definition_size");
static_assert(offsetof(firing_position_definition, flags) == 0x10, "firing_position_definition_flags_offset");
static_assert(offsetof(firing_position_definition, sector) == 0x18, "firing_position_definition_sector_offset");
static_assert(offsetof(firing_position_definition, normal) == 0x1c, "firing_position_definition_normal_offset");
static_assert(offsetof(firing_position_definition, facing) == 0x24, "firing_position_definition_facing_offset");

#endif // AI_FIRING_POSITION_DEFINITION_H
