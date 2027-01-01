#ifndef PHYSICS_COLLISION_TEST_FLAGS_H
#define PHYSICS_COLLISION_TEST_FLAGS_H

#include <stddef.h>

enum e_collision_test_flags
{
    _collision_test_structure_bit = 0,
    _collision_test_water_bit = 1,
    _collision_test_media_bit = 2,
    _collision_test_instanced_geometry_bit = 3,
    _collision_test_phantoms_bit = 5,
    _collision_test_ignore_nonpathfindable_objects_bit = 6,
    _collision_test_ignore_ai_bit = 7,
    _collision_test_ignore_cinematic_collision_bit = 8,
    _collision_test_ignore_dead_bipeds_bit = 9,
    _collision_test_ignore_passthrough_bipeds_bit = 10,
    _collision_test_front_facing_surfaces_bit = 11,
    _collision_test_back_facing_surfaces_bit = 12,
    _collision_test_ignore_two_sided_surfaces_bit = 13,
    _collision_test_ignore_invisible_surfaces_bit = 14,
    _collision_test_ignore_breakable_surfaces_bit = 15,
    _collision_test_early_out_bit = 16,
    _collision_test_try_to_keep_location_valid_bit = 17,
    _collision_test_ignore_non_blocking_objects_bit = 18,
    _collision_test_ignore_camera_passthrough_bit = 19,
    _collision_test_ignore_attached_objects_bit = 20,
    _collision_test_ignore_secondary_flag_objects_bit = 21
};

// Collision test flags pair a collision mask with an object-type mask.
struct s_collision_test_flags
{
    unsigned long collision_flags;
    unsigned long object_flags;
};

static inline s_collision_test_flags collision_test_flags_new(unsigned long collision_flags, unsigned long object_flags)
{
    s_collision_test_flags result = {collision_flags, object_flags};
    return result;
}

static_assert(sizeof(s_collision_test_flags) == 8, "collision_flags_size");
static_assert(offsetof(s_collision_test_flags, object_flags) == 4, "collision_flags_object_offset");

// Named flag sets defined (with their startup initializers) in collisions.cpp and real_math.cpp.
extern s_collision_test_flags k_collision_test_all_objects;
extern s_collision_test_flags k_projectiles_collision_test_flags;
extern s_collision_test_flags k_projectiles_fat_collision_test_flags;
extern s_collision_test_flags k_ai_melee_collision_flags;
extern s_collision_test_flags k_aim_assist_los_collision_flags;
extern s_collision_test_flags k_collision_test_visibility;
extern s_collision_test_flags k_collision_test_visibility_first_person;
extern s_collision_test_flags k_unit_access_collision_flags;
extern s_collision_test_flags k_biped_camera_collision_flags;
extern s_collision_test_flags k_unit_enter_seat_collision_flags;
extern s_collision_test_flags k_biped_footstep_collision_flags;
extern s_collision_test_flags k_placement_test_collision_flags;
extern s_collision_test_flags k_flying_vehicle_collision_flags;
extern s_collision_test_flags k_ai_line_of_sight_default_flags;
extern s_collision_test_flags k_collision_test_none;
extern s_collision_test_flags k_collision_test_structure;
extern s_collision_test_flags k_biped_ground_collision_flags;
extern s_collision_test_flags k_collision_test_structure_and_water;
extern s_collision_test_flags k_collision_test_camera;

#endif // PHYSICS_COLLISION_TEST_FLAGS_H
