#ifndef NETWORKING_LOGIC_NETWORK_ELECTION_REFUSE_REASON_TYPES_H
#define NETWORKING_LOGIC_NETWORK_ELECTION_REFUSE_REASON_TYPES_H
// Why a peer refuses election participation (c_network_session::handle_election). Names are
// the join table's "no-reason-given". Every value below is stored under the same condition
enum e_network_election_refuse_reason
{
    _network_election_refuse_none = 0,
    _network_election_refuse_unknown_session = 1,
    _network_election_refuse_not_established = 2,
    _network_election_refuse_leaving = 3,
    _network_election_refuse_still_connected = 4,
    _network_election_refuse_local_host = 5,
    _network_election_refuse_alternate_host = 6,
    _network_election_refuse_unknown_stranger = 9,
};
#endif
