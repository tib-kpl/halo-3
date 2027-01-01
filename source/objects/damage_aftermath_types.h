#ifndef OBJECTS_DAMAGE_AFTERMATH_TYPES_H
#define OBJECTS_DAMAGE_AFTERMATH_TYPES_H

#include "objects/damage_owner.h"
#include "objects/object_types.h"
#include "math/real_math_types.h"

enum e_damage_aftermath_flags
{
    _damage_aftermath_body_depleted_bit = 0,
    _damage_aftermath_shield_depleted_bit = 1,
    _damage_aftermath_area_of_effect_bit = 2,
    _damage_aftermath_body_damaged_bit = 3,
    _damage_aftermath_headshot_bit = 4,
    _damage_aftermath_silent_bit = 5,
    _damage_aftermath_cannot_die_bit = 6,
    _damage_aftermath_accelerated_bit = 7,
    _damage_aftermath_aoe_core_bit = 8,
    _damage_aftermath_delete_object_bit = 9,
    _damage_aftermath_emp_bit = 10,
    _damage_aftermath_silent_kill_bit = 11
};

// Damage aftermath result shared by creatures and units.
struct s_damage_aftermath_result_data
{
    unsigned char reporting_info;
    char spare_before_flags[3];
    unsigned long flags;
    long damage_definition_index;
    union
    {
        s_damage_owner owner;
        struct
        {
            long owner_player_index;
            long damage_owner_object_index;
            signed char owner_team;
            char spare_after_owner_team[3];
        };
    };
    real_vector3d direction;
    real_point3d epicenter;
    float scale;
    float shake_scale;
    long body_part;
    unsigned short node_index;
    char spare_before_body_damage[2];
    float body_damage;
    float shield_damage;
    float distance;
    long ping_type;
    long response_metadata;
};

#endif // OBJECTS_DAMAGE_AFTERMATH_TYPES_H
