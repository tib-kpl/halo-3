#ifndef PHYSICS_CHARACTER_PHYSICS_MODE_FLYING_H
#define PHYSICS_CHARACTER_PHYSICS_MODE_FLYING_H

#include <stddef.h>
#include "math/real_math_types.h"

struct s_character_physics_move_output_datum;
struct s_character_physics_move_input_datum;
struct s_character_physics_update_output_datum;
struct s_character_physics_update_input_datum;

// initialize clears the counter and velocity vector.
class c_character_physics_mode_flying_datum
{
public:
    __forceinline void initialize()
    {
        extern const real_vector3d *global_zero_vector3d;
        m_turning_disabled_counter = 0;
        m_axis = *global_zero_vector3d;
    }
    __forceinline void dispose() {}
    void update(s_character_physics_update_output_datum *output, const s_character_physics_update_input_datum *input);
    void update_animation(s_character_physics_update_output_datum *output,
                          const s_character_physics_update_input_datum *input);
    void snap_facing(real_vector3d *forward, real_vector3d *up, const s_character_physics_update_input_datum *input);
    __forceinline void move(s_character_physics_move_output_datum *output,
                            const s_character_physics_move_input_datum *input)
    {
    }
    void disable_turning();
    bool is_turning_disabled() const { return m_turning_disabled_counter > 0; }

    long m_turning_disabled_counter;
    real_vector3d m_axis;
};

static_assert(sizeof(c_character_physics_mode_flying_datum) == 0x10, "character_physics_flying_size");
static_assert(offsetof(c_character_physics_mode_flying_datum, m_axis) == 4, "character_physics_flying_axis_offset");

#endif // PHYSICS_CHARACTER_PHYSICS_MODE_FLYING_H
