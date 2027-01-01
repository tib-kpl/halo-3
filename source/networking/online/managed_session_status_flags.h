#ifndef NETWORKING_ONLINE_MANAGED_SESSION_STATUS_FLAGS_H
#define NETWORKING_ONLINE_MANAGED_SESSION_STATUS_FLAGS_H

enum e_managed_session_status_flags
{
    _managed_session_status_creating_bit = 0,
    _managed_session_status_created = 1,
    _managed_session_status_created_bit = 1,
    _managed_session_status_create_failed_bit = 2,
    _managed_session_status_host_migration_in_progress_bit = 3,
    _managed_session_status_host_migration_complete_bit = 4,
    _managed_session_status_players_add_in_progress_bit = 5,
    _managed_session_status_players_add_succeeded_bit = 6,
    _managed_session_status_players_add_failed_bit = 7,
    _managed_session_status_game_start_in_progress_bit = 8,
    _managed_session_status_game_start_succeeded_bit = 9,
    _managed_session_status_game_start_failed_bit = 10,
    _managed_session_operation_in_progress_bit = 11,
    _managed_session_status_game_end_in_progress_bit = 11,
    _managed_session_end_succeeded_bit = 12,
    _managed_session_status_game_end_succeeded_bit = 12,
    _managed_session_end_failed_bit = 13,
    _managed_session_status_game_end_failed_bit = 13
};

#endif // NETWORKING_ONLINE_MANAGED_SESSION_STATUS_FLAGS_H
