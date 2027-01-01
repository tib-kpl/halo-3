#ifndef SIMULATION_PLAYER_ACTION_H
#define SIMULATION_PLAYER_ACTION_H

#include "units/unit_control.h"
#include "game/player_interaction.h"
#include "game/player_types.h"

// PC KBM: Action ([E]) without Reload ([R]) carries a reload-suppression bit in the unused
// tertiary-trigger rising-edge slot (bit 10) of the 14-bit lockstep-serialized action_flags.
enum { k_player_action_flag_suppress_reload = 10 };

enum e_player_action_control_flags
{
    _player_action_control_crouch_bit = 0,
    _player_action_control_jump_bit = 1,
    _player_action_control_user1_bit = 2,
    _player_action_control_use_equipment_bit = 4,
    _player_action_control_melee_bit = 5,
    _player_action_control_fire_primary_bit = 6,
    _player_action_control_camo_bit = 7,
    _player_action_control_equipment_secondary_bit = 8,
    _player_action_control_throw_grenade_bit = 9,
    _player_action_control_vehicle_boost_bit = 11,
    _player_action_control_lower_weapon_bit = 14,
    _player_action_control_fire_primary_trigger_bit = 18,
    _player_action_control_fire_secondary_trigger_bit = 19,
    _player_action_control_fire_0_bit = 20,
    _player_action_control_fire_1_bit = 21,
    _player_action_control_user2_bit = 22,
    _player_action_control_fire_left_trigger_bit = 23,
    _player_action_control_fire_right_trigger_bit = 24,
    _player_action_control_fire_2_bit = 25,
    _player_action_control_fire_3_bit = 26,
    _player_action_control_user3_bit = 27,
    _player_action_control_action_bit = 28,
    _player_action_control_reload_primary_bit = 29,
    _player_action_control_reload_secondary_bit = 30,
    _player_action_control_seat_melee_bit = 31
};

enum e_player_action_button_flags
{
    _player_action_button_primary_down_bit = 0,
    _player_action_button_primary_held_bit = 1,
    _player_action_button_primary_pressed_bit = 2,
    _player_action_button_primary_released_bit = 3,
    _player_action_button_secondary_down_bit = 4,
    _player_action_button_secondary_held_bit = 5,
    _player_action_button_secondary_pressed_bit = 6,
    _player_action_button_secondary_released_bit = 7,
    _player_action_button_tertiary_down_bit = 8,
    _player_action_button_tertiary_held_bit = 9,
    _player_action_button_tertiary_released_bit = 11,
    _player_action_button_skip_cinematic_bit = 12,
    _player_action_button_toggle_scoreboard_bit = 13
};

enum e_player_action_vertical_throttle_flags
{
    _player_action_vertical_throttle_up_bit = 0,
    _player_action_vertical_throttle_down_bit = 1
};

struct player_action
{
    long unit_valid;
    unsigned char unit_flags;
    unsigned long flags;
    real_euler_angles2d facing;
    union
    {
        real_point2d move;
        real_vector2d move_vector;
        s_player_input_pair target;
    };
    union
    {
        unsigned char byte;
        bool map_editor_rotation_valid;
    };
    union
    {
        real_point2d extra;
        s_player_input_pair extra_input;
    };
    unsigned short extra_short;
    float primary, secondary;
    unsigned short action_flags;
    s_unit_weapon_set weapons;
    short grenade;
    short zoom;
    s_player_action_context action_context;
    s_aim_assist_targeting_result aim_assist;
    bool velocity_exceeds_motion_tracker_threshold;
};

static_assert(sizeof(player_action) == 0x74, "player_action_size");
static_assert(offsetof(player_action, action_flags) == 0x34, "player_action_flags_offset");
static_assert(offsetof(player_action, zoom) == 0x3c, "player_action_zoom_offset");
static_assert(offsetof(player_action, action_context) == 0x40, "player_action_context_offset");
static_assert(offsetof(player_action, aim_assist) == 0x4c, "player_action_aim_assist_offset");
static_assert(offsetof(player_action, velocity_exceeds_motion_tracker_threshold) == 0x70,
              "player_action_velocity_offset");

static_assert(offsetof(player_action, target) == 0x14, "player_action_target_offset");
static_assert(offsetof(player_action, move_vector) == 0x14, "player_action_move_vector_offset");
static_assert(offsetof(player_action, extra_input) == 0x20, "player_action_extra_input_offset");

#endif // SIMULATION_PLAYER_ACTION_H
