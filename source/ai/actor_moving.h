#ifndef AI_ACTOR_MOVING_H
#define AI_ACTOR_MOVING_H

#include <stddef.h>

#include "ai/pathfinding_mode_types.h"

#include "math/real_math_types.h"
#include "cseries/cseries_wrapped.h"
#include "ai/sector_ref.h"
#include "ai/firing_position_ref.h"
#include "ai/ai_point3d.h"
#include "ai/ai_actions.h"
#include "ai/reserved_hints.h"

struct firing_position_ref;
class c_path_destination;

enum e_destination_type
{
    _destination_none = 0,
    _destination_point = 1,
    _destination_air_point = 2,
    _destination_firing_position = 3,
    _destination_prop = 4,
    k_destination_type_count = 5
};

enum e_destination_flags
{
    _destination_flag_pass_through_facing = 0,
    _destination_flag_destination_facing = 1,
    _destination_flag_dont_stop = 2,
    _destination_flag_has_action = 3, // action pending (posture, corner, land set it; equals compares action)
    _destination_flag_hover_approach = 4,
    _destination_flag_perch_firing_position = 5,
    _destination_flag_air_firing_position = 6,
    k_destination_flags_count = 7
};

enum e_actor_evade_direction
{
    _actor_evade_left = 0,
    _actor_evade_right = 1,
    _actor_evade_forward = 2,
    _actor_evade_backward = 3,
    k_actor_evade_direction_count = 4
};

enum e_vehicle_driver_type
{
    _vehicle_driver_none = 0,
    _vehicle_driver_passenger = 1,
    _vehicle_driver_nondirectional_flying = 2,
    _vehicle_driver_nondirectional_ground = 3,
    _vehicle_driver_directional_flying = 4,
    _vehicle_driver_directional_ground = 5
};

enum e_actor_behavior_mode
{
    _actor_behavior_mode_idle = 0,
    _actor_behavior_mode_alert = 1,
    _actor_behavior_mode_search = 2,
    _actor_behavior_mode_cautious = 3,
    _actor_behavior_mode_combat = 4,
    _actor_behavior_mode_flee = 5
};

// Every method kept out
// type: 0 none, 1 point, 2 air point, 3 firing position, 4 prop.
class c_destination_orders
{
public:
    void clear();
    bool equals(long actor_index, c_destination_orders *other);
    bool ground_destination();
    bool air_destination();
    bool to_raw(long actor_index, c_path_destination *destination, e_pathfinding_mode *mode);
    __declspec(noalias) bool to_point(c_ai_point3d *point, c_sector_ref *sector);
    __forceinline bool to_point(real_point3d *point, c_sector_ref *sector)
    {
        c_ai_point3d ai_point;
        ai_point.set(point);
        return to_point(&ai_point, sector);
    }
    bool to_air_point(c_ai_point3d *point);
    __forceinline bool to_air_point(real_point3d *point)
    {
        c_ai_point3d ai_point;
        ai_point.set(point);
        return to_air_point(&ai_point);
    }
    bool to_firing_position(firing_position_ref reference);
    bool to_prop(long prop_ref_index);
    bool corner(long actor_index, const c_ai_point3d *point, real_vector3d *normal, short corner_type,
                bool corner_flag);
    bool posture(long actor_index, const c_ai_point3d *point, real_vector3d *facing, long posture_name);
    bool perch(long actor_index, real_vector3d *normal);
    bool land(long actor_index);
    __forceinline bool test(e_destination_flags flag) { return flags.test(flag); }
    __forceinline void set(e_destination_flags flag) { set(flag, true); }
    __forceinline void set(e_destination_flags flag, bool value) { flags.set(flag, value); }

    short type;
    c_flags<e_destination_flags, short, k_destination_flags_count> flags;
    union
    {
        struct
        {
            c_ai_point3d point;
            c_sector_ref sector;
        } point_destination; // types 1, 2
        long firing_position_index; // type 3: firing_position_ref (two shorts)
        firing_position_ref firing_position;
        long prop_ref_index; // type 4
    };
    long target_index; // object (to_prop: prop state's, else the prop ref's)
    float f1c;
    float f20;
    float f24;
    float f28;
    real_vector3d m_destination_facing;
    c_ai_action action;
};

static_assert(sizeof(c_destination_orders) == 0x68, "destination_orders_size");
static_assert((offsetof(c_destination_orders, target_index)) == 0x18, "destination_orders_offset_target_index");
static_assert((offsetof(c_destination_orders, m_destination_facing)) == 0x2c, "destination_orders_offset_facing");
static_assert((offsetof(c_destination_orders, action)) == 0x38, "destination_orders_offset_action");

#include "ai/actor_moving_functions.h"

float rays_nearest_distance(real_point2d *, real_vector2d *, real_point2d *, real_vector2d *, bool *, float *, float *);

enum e_deceleration_obstacle_results;
float deceleration_obstacle_attenuation(long actor_index, long object_index, float radius, float deceleration_distance,
                                        float deceleration_velocity, float stop_distance,
                                        const real_vector2d *direction, real_point3d *obstacle_position_out,
                                        float *obstacle_radius_out, e_deceleration_obstacle_results *results);

#endif // AI_ACTOR_MOVING_H
