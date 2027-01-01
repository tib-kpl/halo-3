#ifndef SCENARIO_SCENARIO_SKY_H
#define SCENARIO_SCENARIO_SKY_H

struct s_game_cluster_bit_vectors;
struct scenario;

class c_scenerio_sky_objects_helper
{
public:
    static long create_sky_object(long sky_index);
    static const s_game_cluster_bit_vectors *
    calculate_sky_object_cluster_visibility(long object_index, s_game_cluster_bit_vectors *cluster_visibility);
};

void scenario_sky_objects_initialize(void);
void scenario_sky_objects_dispose(void);
void scenario_sky_objects_initialize_for_new_map(void);
void scenario_sky_objects_dispose_from_old_map(void);
#endif // SCENARIO_SCENARIO_SKY_H
