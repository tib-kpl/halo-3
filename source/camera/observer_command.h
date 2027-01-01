#ifndef CAMERA_OBSERVER_COMMAND_H
#define CAMERA_OBSERVER_COMMAND_H

#include <stddef.h>
#include "math/real_math_types.h"
#include "math/matrix_math_types.h"
#include "camera/observer_depth_of_field_types.h"

enum e_observer_command_flags
{
    _observer_command_valid_bit = 0,
    _observer_command_cut_bit = 3,
    _observer_command_ignore_collision_bit = 4,
    _observer_command_update_ignore_objects_bit = 5,
    _observer_command_use_cached_ignore_objects_bit = 6,
    _observer_command_paused_bit = 7,
    _observer_command_use_focus_matrix_bit = 8,
    _observer_command_focus_offset_in_view_space_bit = 9,
    _observer_command_has_parent_position_bit = 10,
    _observer_command_custom_fov_bit = 11,
    _observer_command_smooth_collision_bit = 12,
    _observer_command_has_physics_pill_bit = 13,
};

enum e_observer_parameter_flags
{
    _observer_parameter_flag_snap_bit = 1
};

struct s_observer_command
{
    unsigned long flags;
    real_point3d position;
    real_point3d focus_position;
    real_vector2d focus_offset;
    float focus_distance;
    float field_of_view;
    real_vector3d forward;
    real_vector3d up;
    // Point view of the velocity for the point validation helpers.
    union
    {
        real_vector3d velocity;
        real_point3d velocity_as_point;
    };
    real_matrix4x3 focus_matrix;
    long crosshair_type;
    real_point3d parent_position;
    float timer;
    long ignore_object_indices[2];
    long ignore_object_count;
    real_point3d pill_base;
    float pill_height;
    float pill_width;
    unsigned char parameter_flags[8];
    float parameter_timers[6];
    s_observer_depth_of_field depth_of_field;
};

static_assert(sizeof(s_observer_command) == 236, "observer_command_size");
static_assert(offsetof(s_observer_command, focus_distance) == 36, "observer_command_focus_distance_offset");
static_assert(offsetof(s_observer_command, field_of_view) == 40, "observer_command_fov_offset");
static_assert(offsetof(s_observer_command, forward) == 44, "observer_command_forward_offset");
static_assert(offsetof(s_observer_command, up) == 56, "observer_command_up_offset");

static_assert(offsetof(s_observer_command, velocity) == 68, "observer_command_velocity_offset");
static_assert(offsetof(s_observer_command, parameter_flags) == 184, "observer_command_parameter_flags_offset");
static_assert(offsetof(s_observer_command, parameter_timers) == 192, "observer_command_parameter_timers_offset");

#endif // CAMERA_OBSERVER_COMMAND_H
