#ifndef AI_DIALOGUE_STATE_TYPES_H
#define AI_DIALOGUE_STATE_TYPES_H

enum e_dialogue_state
{
    _dialogue_state_none = 0,
    _dialogue_state_idle = 1,
    _dialogue_state_alert = 2,
    _dialogue_state_combat = 3,
    _dialogue_state_searching = 4,
    _dialogue_state_abandoned = 5,
    _dialogue_state_postcombat = 6
};

#endif // AI_DIALOGUE_STATE_TYPES_H
