#ifndef NETWORKING_SESSION_NETWORK_SESSION_JOIN_REQUEST_TYPES_H
#define NETWORKING_SESSION_NETWORK_SESSION_JOIN_REQUEST_TYPES_H

#include "game/player_types.h"
#include "networking/transport/transport_security.h"
#include <stddef.h>

// Session join request payload types (0x878 bytes total in s_network_session_join_request).
struct s_network_session_join_request_peer // 0x38
{
    s_transport_secure_address address; // "joining-peer-address"
    long network_version; // "joining-network-version-number"
    long player_indices[4]; // "user-player-index" per controller; NONE: "joining-peer-player-valid" false
};
struct s_network_session_join_request_player // 0x40
{
    s_player_identifier player_identifier; // "joining-peer-player-id"
    unsigned __int64 player_xuid; // "joining-peer-player-xuids"
    bool is_silver_or_gold_live; // "joining-peer-is-silver-or-gold-live"
    bool is_online_enabled; // "joining-peer-is-online-enabled"
    bool is_guest; // network_session.cpp copies the player's client.guest
    bool is_bot; // network_session.cpp copies the player's client.bot
    s_queried_player_global_statistics global_statistics;
    s_queried_player_hopper_statistics hopper_statistics;
};
struct s_network_session_join_request_payload
{
    long payload_type; // "payload-type"
    char payload_data[0xdc - 4]; // the payload_type's data (raw until typed)
};
struct s_network_session_join_request
{
    unsigned __int64 join_nonce; // "join-nonce"
    unsigned __int64 join_party_nonce; // "join-party-nonce"
    long joining_peer_count;
    s_network_session_join_request_peer joining_peers[16];
    long joining_player_count; // "joining-player-count"
    s_network_session_join_request_player joining_players[16];
    bool join_from_recruiting; // "join-from-recruiting"
    s_network_session_join_request_payload payload;
};
static_assert(sizeof(s_network_session_join_request) == 0x878, "network_session_join_request_size_check");

static_assert(sizeof(s_network_session_join_request_peer) == 0x38, "network_session_join_peer_size");
static_assert(sizeof(s_network_session_join_request_player) == 0x40, "network_session_join_player_size");
static_assert(sizeof(s_network_session_join_request_payload) == 0xdc, "network_session_join_payload_size");
static_assert(offsetof(s_network_session_join_request, joining_peers) == 0x14, "network_session_join_peers_offset");
static_assert(offsetof(s_network_session_join_request, joining_players) == 0x398,
              "network_session_join_players_offset");
static_assert(offsetof(s_network_session_join_request, payload) == 0x79c, "network_session_join_payload_offset");

#endif
