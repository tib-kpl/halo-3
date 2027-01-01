#ifndef PHYSICS_CHARACTER_PHYSICS_OUTPUT_H
#define PHYSICS_CHARACTER_PHYSICS_OUTPUT_H

#include <stddef.h>

#include "math/matrix_math_types.h"

enum e_character_physics_output_flags
{
    _character_physics_output_at_rest_bit = 0,
    _character_physics_output_climbing_bit = 2,
    _character_physics_output_update_melee_bump_bit = 4,
    _character_physics_output_melee_bump_bit = 5
};

// What one character physics update reports back to its motor program (0x70 bytes).
struct s_character_physics_update_output_datum
{
    enum e_animation_state
    {
        _animation_state_none = 0,
        _animation_state_idle = 1,
        _animation_state_move_right = 2,
        _animation_state_move_left = 3,
        _animation_state_move_front = 4,
        _animation_state_move_back = 5,
        _animation_state_stunned_right = 6,
        _animation_state_stunned_left = 7,
        _animation_state_stunned_front = 8,
        _animation_state_stunned_back = 9,
        // the climbing (sentinel) mode sets these from the vertical movement input
        _animation_state_climb_up = 10,
        _animation_state_climb_down = 11
    };

    unsigned long flags;
    e_animation_state animation_state;
    union
    {
        bool animation_state_valid;
        bool moving;
        bool value;
    };
    real_vector3d velocity;
    union
    {
        real_vector3d facing;
        real_vector3d forward;
    };
    real_vector3d up;
    real_matrix3x3 localized_physics_space_rotation; // (ground update copies its support rotation)
    bool origin_valid;
    real_point3d origin;
    real_vector3d previous_external_velocity;
};

static_assert(sizeof(s_character_physics_update_output_datum) == 0x70, "char_phys_output_size");
static_assert(offsetof(s_character_physics_update_output_datum, localized_physics_space_rotation) == 0x30,
              "char_phys_output_off_rotation");

#endif // PHYSICS_CHARACTER_PHYSICS_OUTPUT_H
