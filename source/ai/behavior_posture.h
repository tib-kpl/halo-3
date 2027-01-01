#ifndef AI_BEHAVIOR_POSTURE_H
#define AI_BEHAVIOR_POSTURE_H

#include "ai/behavior_posture_table.h"

// Posture lookup defined in source/ai/actor_moving.cpp.
extern "C" long actor_get_posture(unsigned short actor_index);

#endif // AI_BEHAVIOR_POSTURE_H
