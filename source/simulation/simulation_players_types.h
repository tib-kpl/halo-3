#ifndef SIMULATION_SIMULATION_PLAYERS_TYPES_H
#define SIMULATION_SIMULATION_PLAYERS_TYPES_H

#include "game/player_types.h"
#include "units/unit_control.h"
#include <stddef.h>
#include <string.h>

#include "simulation/player_action.h"

struct s_player_motion;
struct s_player_prediction;
class c_simulation_world;

enum e_simulation_player_type
{
    _simulation_player_type_none = -1,
    _simulation_player_type_local_authority = 0,
    _simulation_player_type_distributed_client_local = 1,
    _simulation_player_type_distributed_authority_local = 2,
    _simulation_player_type_synchronous_remote = 3,
    _simulation_player_type_distributed_server_remote = 4,
    _simulation_player_type_distributed_client_remote = 5,
    k_simulation_player_type_count = 6
};

enum e_simulation_player_update_type
{
    _simulation_player_update_type_left_game = 0,
    _simulation_player_update_type_swap = 1,
    _simulation_player_update_type_remove = 2,
    _simulation_player_update_type_added = 3,
    _simulation_player_update_type_configuration = 4,
    k_simulation_player_update_type_count = 5
};

class c_simulation_player
{
public:
    c_simulation_player()
    {
        m_control_index = -1;
        m_player_index = -1;
        m_state = _simulation_player_type_none;
        memset(&m_identifier, 0, sizeof(m_identifier));
        m_world = 0;
        m_active = false;
        m_pending_deletion = false;
    }
    ~c_simulation_player() {}
    bool generate_action(player_action *, unsigned long *);
    bool generate_prediction(s_player_prediction *prediction);
    bool build_motion_data(const player_action *, bool, s_player_motion *) const;
    void handle_local_input(const player_action *, unsigned long);
    bool exists() const { return m_control_index != -1; }
    bool is_predictive() const { return m_state == _simulation_player_type_distributed_server_remote; }
    bool active() const { return m_active; }
    bool pending_deletion() const { return m_pending_deletion; }
    long get_player_index() const { return m_player_index; }
    void get_machine_identifier(s_machine_identifier *identifier) const { *identifier = m_machine_identifier; }
    void set_active(bool value) { m_active = value; }
    void set_pending_deletion(bool value) { m_pending_deletion = value; }

    long m_control_index;
    long m_player_index;
    long m_state;
    s_player_identifier m_identifier;
    s_machine_identifier m_machine_identifier;
    c_simulation_world *m_world;
    bool m_pending_deletion;
    bool m_active;
    long m_last_time;
    player_action m_last_action;
    unsigned long m_last_action_flags;
};

static_assert(sizeof(void *) != 4 || ((sizeof(c_simulation_player) == 0xa0)), "simulation_player_size");
static_assert(sizeof(void *) != 4 || ((offsetof(c_simulation_player, m_active) == 0x21)),
              "simulation_player_active_offset");
static_assert(sizeof(void *) != 4 || offsetof(c_simulation_player, m_world) == 0x1c, "simulation_player_world_offset");
static_assert(sizeof(void *) != 4 || offsetof(c_simulation_player, m_last_time) == 0x24,
              "simulation_player_last_time_offset");
static_assert(sizeof(void *) != 4 || ((offsetof(c_simulation_player, m_last_action) == 0x28)),
              "simulation_player_action_offset");

#endif
