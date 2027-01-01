#ifndef AI_AI_ACTIONS_H
#define AI_AI_ACTIONS_H

#include <stddef.h>

#include "math/real_math_types.h"
#include "ai/sector_ref.h"
#include "ai/ai_point3d.h"
#include "ai/ai_direction.h"

extern const real_point3d *global_origin3d; // math/real_math.h

enum e_ai_action_result
{
    _ai_action_result_in_progress = 0,
    _ai_action_result_succeeded = 1,
    _ai_action_result_failed = 2
};

enum e_ai_action_type
{
    _ai_action_none = 0,
    _ai_action_posture = 1,
    _ai_action_corner = 2,
    _ai_action_perch = 3,
    _ai_action_land = 4,
    _ai_action_animation = 5,
    _ai_action_face = 9
};

// type selects the action: 1 posture, 2 corner, 3 perch, 4 land, 5 animation, 9 ticks countdown.
class c_ai_action
{
public:
    __forceinline void clear()
    {
        type = _ai_action_none;
        point_valid = false;
        b5 = false;
        ticks = 0;
        posture_name = -1;
        impulse_index = 0;
        point.set(global_origin3d, -1, -1);
        direction.clear();
    }
    __forceinline bool valid() { return type != _ai_action_none; }
    __forceinline bool setup_corner(const c_ai_point3d *corner_point, const c_ai_direction *corner_direction,
                                    short corner_type, bool corner_flag)
    {
        type = _ai_action_corner;
        point_valid = corner_point != 0;
        if (corner_point)
            point = *corner_point;
        if (corner_direction)
            direction = *corner_direction;
        else
            direction.clear();
        this->corner_type = corner_type;
        this->corner_flag = corner_flag;
        return true;
    }
    __forceinline bool setup_posture(const c_ai_point3d *posture_point, const c_ai_direction *posture_direction,
                                     long posture_name)
    {
        type = _ai_action_posture;
        point_valid = posture_point != 0;
        if (posture_point)
            point = *posture_point;
        if (posture_direction)
            direction = *posture_direction;
        else
            direction.clear();
        this->posture_name = posture_name;
        return true;
    }
    __forceinline bool setup_perch(const c_ai_point3d *perch_point, const real_vector3d *normal)
    {
        bool result = false;
        if (perch_point && normal)
        {
            type = _ai_action_perch;
            point_valid = true;
            point = *perch_point;
            direction.to_vector(normal);
            result = true;
        }
        return result;
    }
    __forceinline bool setup_land(const c_ai_point3d *land_point)
    {
        bool result = false;
        if (land_point)
        {
            type = _ai_action_land;
            point_valid = true;
            point = *land_point;
            direction.clear();
            result = true;
        }
        return result;
    }
    __forceinline bool setup_animation(const c_ai_direction *animation_direction, long impulse_index)
    {
        type = _ai_action_animation;
        point_valid = false;
        if (animation_direction)
            direction = *animation_direction;
        else
            direction.clear();
        this->impulse_index = impulse_index;
        return true;
    }
    bool get_entry_point(long actor_index, const c_ai_point3d *point, const c_sector_ref *sector,
                         c_ai_point3d *out_point, real_vector3d *out_vector, c_sector_ref *out_sector);
    e_ai_action_result execute(long actor_index);

    long type;
    bool point_valid; // setup_*: point given (posture, corner), always (perch, land), never (animation)
    bool b5; // only ever cleared
    short ticks;
    union // 0x08 per type
    {
        long posture_name; // type 1: posture_info_get_by_name
        long impulse_index; // type 5: actor_impulse_submit
        struct // type 2: runtime_cornering_get_entry
        {
            short corner_type;
            bool corner_flag;
            char pad_b;
        };
    };
    c_ai_point3d point;
    c_ai_direction direction;
};

static_assert(sizeof(c_ai_action) == 0x30, "ai_action_size");
static_assert((offsetof(c_ai_action, direction)) == 0x1c, "ai_action_direction_offset");

struct object_marker;

void actor_stow_weapon(long actor_index, bool stow, bool force);
bool actor_exit_posture(long actor_index);
bool ai_resurrect_get_marker(long object_index, object_marker *marker, bool *marker_up);
long actor_resurrect(long unit_index, short team, short resurrect_type, short squad_index);
bool process_pending_ground_actions(long actor_index);
bool actor_evade(long actor_index);
bool ai_handle_resurrection(long unit_index);

struct object_placement_data;

extern "C" void object_get_action_points(long object_index, object_placement_data *out);

#endif // AI_AI_ACTIONS_H
