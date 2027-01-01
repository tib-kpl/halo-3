#ifndef AI_AI_INFORMATION_DATA_H
#define AI_AI_INFORMATION_DATA_H

enum e_ai_information_type
{
    _ai_information_none = 0,
    _ai_information_allegiance_incident = 1,
    _ai_information_enemy_sighted = 2,
    _ai_information_prop_perceived = 3,
    _ai_information_combat_alert = 4,
    _ai_information_prop_killed = 5
};

struct ai_information_data
{
    union
    {
        long values[6];
        struct
        {
            long type;
            long prop_index;
            long object_index;
        };
        // Type 1: an allegiance incident between two teams, passed to game_allegiance_incident.
        struct
        {
            long type;
            long prop_index;
            short team;
            short other_team;
            short incident;
        } allegiance_incident;
    };
};

static_assert(sizeof(void *) != 4 || (sizeof(ai_information_data) == 24), "ai_information_data_size_check");

#endif // AI_AI_INFORMATION_DATA_H
