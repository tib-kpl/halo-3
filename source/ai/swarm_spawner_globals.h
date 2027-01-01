#ifndef AI_SWARM_SPAWNER_GLOBALS_H
#define AI_SWARM_SPAWNER_GLOBALS_H

// Thread-local nondeterministic swarm counter.
extern "C"
{
    extern __declspec(thread) unsigned short *g_swarm_nondeterministic_counter;
}

#endif
