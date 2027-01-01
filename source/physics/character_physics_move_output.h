#ifndef PHYSICS_CHARACTER_PHYSICS_MOVE_OUTPUT_H
#define PHYSICS_CHARACTER_PHYSICS_MOVE_OUTPUT_H

#include "physics/havok_contact_point_reference.h"

enum e_character_physics_move_output_flags
{
    _character_physics_move_output_ground_contact_bit = 0,
    _character_physics_move_output_landed_bit = 1
};

// 16-byte result of a character physics move, consumed by the biped motor system.
struct s_character_physics_move_output_datum
{
    bool flags_test(long bit) const { return (flags & (1UL << bit)) != 0; }
    void set_flag(long bit, bool value)
    {
        unsigned long mask = 1UL << bit;
        if (value)
            flags |= mask;
        else
            flags &= ~mask;
    }
    long object_index;
    unsigned long flags;
    s_havok_contact_point_reference contact;
    long material;
};

static_assert(sizeof(s_character_physics_move_output_datum) == 16, "character_physics_move_output_size");

#endif // PHYSICS_CHARACTER_PHYSICS_MOVE_OUTPUT_H
