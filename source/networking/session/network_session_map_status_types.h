#ifndef NETWORKING_SESSION_NETWORK_SESSION_MAP_STATUS_TYPES_H
#define NETWORKING_SESSION_NETWORK_SESSION_MAP_STATUS_TYPES_H

// s_network_session_peer_properties::map_status (network_session_interface sets 0..4; "peer-map-status" is 3 bits)
enum e_network_session_map_status
{
    _network_session_map_status_none = 0,
    _network_session_map_status_failed = 1,
    _network_session_map_status_precaching = 2,
    _network_session_map_status_precached = 3,
    _network_session_map_status_loaded = 4,
    k_network_session_map_status_count = 5
};

#endif // NETWORKING_SESSION_NETWORK_SESSION_MAP_STATUS_TYPES_H
