#ifndef OBJECTS_DAMAGE_RESPONSE_DATA_H
#define OBJECTS_DAMAGE_RESPONSE_DATA_H

#include <stddef.h>

struct s_damage_model_material;
struct s_model_damage_info;
union real_vector3d;

enum e_damage_response_flags
{
    _damage_response_body_depleted_bit = 0,
    _damage_response_hard_ping_bit = 1,
    _damage_response_delete_object_bit = 2,
    _damage_response_shield_depleted_bit = 3,
    _damage_response_friendly_fire_bit = 4,
    _damage_response_difficulty_scaled_bit = 5,
    _damage_response_killed_instantly_bit = 6,
    _damage_response_headshot_bit = 7,
    _damage_response_primary_target_bit = 8,
    _damage_response_ping_bit = 9,
    _damage_response_ignore_delay_bit = 10
};

struct s_damage_response_data
{
    union
    {
        const s_damage_model_material *section_ref;
        const s_damage_model_material *material;
    };
    const s_model_damage_info *definition;
    short node_index;
    long region_index;
    union
    {
        long aftermath_node_raw;
        long effect_index;
    };
    const real_vector3d *direction;
    float maximum_body_damage;
    float body_damage;
    union
    {
        float body_damage_scale;
        float shield_response;
    };
    float scaled_body_damage;
    float shield_damage_scale;
    union
    {
        unsigned short first_constraint;
        unsigned short broken_constraints;
    };
    union
    {
        unsigned short second_constraint;
        unsigned short loosened_constraints;
    };
    unsigned long flags;
    long response_metadata;
    bool silent;
};

static_assert(sizeof(void *) != 4 || ((sizeof(s_damage_response_data) == 0x3c)), "damage_response_data_size");
static_assert(sizeof(void *) != 4 || ((offsetof(s_damage_response_data, flags) == 0x30)),
              "damage_response_data_flags_offset");
static_assert(sizeof(void *) != 4 || ((offsetof(s_damage_response_data, silent) == 0x38)),
              "damage_response_data_silent_offset");

#endif // OBJECTS_DAMAGE_RESPONSE_DATA_H
