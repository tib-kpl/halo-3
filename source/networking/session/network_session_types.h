#ifndef NETWORKING_SESSION_NETWORK_SESSION_TYPES_H
#define NETWORKING_SESSION_NETWORK_SESSION_TYPES_H

// Leaf header: enums of c_network_session (network_session.h still forward-declares them) for the units that hold
// private copies of the class or of its parameters and cannot include network_session.h or
// network_session_parameters.h yet. network_session_parameters.h includes it. Fold into network_session.h once every
// includer of network_session.h has dropped its own copy of these enums (life_cycle_handler_matchmaking_prepare_map.cpp
// still defines e_network_session_mode).

enum e_network_session_type
{
    _network_session_type_none = 0,
    _network_session_type_squad,
    _network_session_type_group
};

enum e_network_session_state
{
    _network_session_state_none = 0,
    _network_session_state_peer_creating,
    _network_session_state_peer_joining,
    _network_session_state_peer_join_abort,
    _network_session_state_peer_established,
    _network_session_state_peer_leaving,
    _network_session_state_host_established,
    _network_session_state_host_disband,
    _network_session_state_host_handoff,
    _network_session_state_host_reestablish,
    _network_session_state_election,

    k_network_session_state_count
};

// ("none", "idle", "setup", "in-game", ..., "matchmaking-choosing-game") and the assert
// "current_mode>=0 && current_mode<k_network_session_mode_count".
enum e_network_session_mode
{
    _network_session_mode_none = 0,
    _network_session_mode_idle,
    _network_session_mode_setup,
    _network_session_mode_in_game,
    _network_session_mode_end_game,
    _network_session_mode_post_game,
    _network_session_mode_matchmaking_start,
    _network_session_mode_matchmaking_searching,
    _network_session_mode_matchmaking_gathering,
    _network_session_mode_matchmaking_slave,
    _network_session_mode_matchmaking_disbanding, // 10
    _network_session_mode_matchmaking_arbitrating,
    _network_session_mode_matchmaking_choosing_game,

    k_network_session_mode_count // 13
};

// Session creation flags (local, squad, matchmaking, group).
enum e_session_creation_flags
{
    _session_creation_flag_local = 0,
    _session_creation_flag_squad,
    _session_creation_flag_matchmaking,
    _session_creation_flag_group,

    k_session_creation_flag_count
};

// (from "no-reason-given" for _none through "holding-in-queue"). Gaps are left open;
// only the values the code
// proves are given: session-disbanded 9 and session-booted 10 (network_join.cpp), aborted 14 and abort-ignored 15
enum e_network_join_refuse_reason
{
    _network_join_refuse_reason_none = 0,
    _network_join_refuse_reason_tried_to_join_self = 1,
    // change_local_state_peer_joining: the host address is our own
    _network_join_refuse_reason_could_not_connect = 2,
    _network_join_refuse_reason_join_timed_out = 3,
    _network_join_refuse_reason_not_found = 4,
    _network_join_refuse_reason_privacy_mode = 5,
    _network_join_refuse_reason_not_joinable = 6,
    _network_join_refuse_reason_squad_full = 7,
    _network_join_refuse_reason_alpha_split_screen = 8,
    _network_join_refuse_reason_session_disbanded = 9,
    _network_join_refuse_reason_session_booted = 10,
    _network_join_refuse_reason_address_invalid =
        11,
    _network_join_refuse_reason_address_failed =
        12,
    _network_join_refuse_reason_too_many_observers =
        13,
    _network_join_refuse_reason_aborted = 14,
    _network_join_refuse_reason_abort_ignored = 15,
    _network_join_refuse_reason_wrong_payload_type =
        16,
    _network_join_refuse_reason_no_reservation =
        17,
    _network_join_refuse_reason_in_matchmaking =
        18,
    _network_join_refuse_reason_player_count_zero =
        19,
    _network_join_refuse_reason_player_not_online_enabled =
        20,
    _network_join_refuse_reason_player_add_pending =
        21,
    _network_join_refuse_reason_player_add_failed =
        22,
    _network_join_refuse_reason_host_time_out = 23,
    _network_join_refuse_reason_rejected_by_host =
        24,
    _network_join_refuse_reason_peer_version_too_low = 25,
    _network_join_refuse_reason_host_version_too_low = 26,
    _network_join_refuse_reason_holding_in_queue = 27,
    _network_join_refuse_reason_still_connected =
        28,
    _network_join_refuse_reason_local_host =
        29,
    _network_join_refuse_reason_alternate_host =
        30,
};

#endif // NETWORKING_SESSION_NETWORK_SESSION_TYPES_H
