#ifndef NETWORKING_LOGIC_LIFE_CYCLE_LIFE_CYCLE_MANAGER_H
#define NETWORKING_LOGIC_LIFE_CYCLE_LIFE_CYCLE_MANAGER_H

// Life-cycle manager state enumeration (ordered by handler registration).
enum e_life_cycle_state
{
    _life_cycle_state_none = 0,
    _life_cycle_state_pre_game,
    _life_cycle_state_start_game,
    _life_cycle_state_in_game,
    _life_cycle_state_end_game_write_stats,
    _life_cycle_state_leaving,
    _life_cycle_state_joining,
    _life_cycle_state_matchmaking_start,
    _life_cycle_state_matchmaking_find_match_client,
    _life_cycle_state_matchmaking_find_match,
    _life_cycle_state_matchmaking_find_and_assemble_match, // 10
    _life_cycle_state_matchmaking_assemble_match,
    _life_cycle_state_matchmaking_arbitration,
    _life_cycle_state_matchmaking_select_host,
    _life_cycle_state_matchmaking_prepare_map,
    _life_cycle_state_in_match,
    _life_cycle_state_end_match_write_stats,
    _life_cycle_state_post_match,

    k_life_cycle_state_count // 18
};

class c_life_cycle_state_handler;
class c_life_cycle_state_manager;
struct s_life_cycle_session_address_state;

extern "C" void life_cycle_update_session_qos_address(c_life_cycle_state_handler *handler,
                                                      s_life_cycle_session_address_state *state);
extern "C" void life_cycle_manager_handle_game_end_errors(c_life_cycle_state_manager *manager);

#endif // NETWORKING_LOGIC_LIFE_CYCLE_LIFE_CYCLE_MANAGER_H
