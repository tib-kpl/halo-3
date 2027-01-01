#ifndef SIMULATION_SIMULATION_UPDATE_METADATA_H
#define SIMULATION_SIMULATION_UPDATE_METADATA_H

enum e_simulation_update_metadata_flags
{
    _simulation_update_metadata_flag_synchronous_client_update_bit = 1,
    _simulation_update_metadata_flag_film_update_bit = 2
};

struct s_simulation_update_metadata
{
    unsigned short flags;
    int async_buffer_position;
    int film_storage_used;
    s_simulation_update_metadata() : flags(0) {}
};

static_assert(sizeof(s_simulation_update_metadata) == 12, "simulation_update_metadata_size");

#endif
