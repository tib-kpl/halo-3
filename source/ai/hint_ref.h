#ifndef AI_HINT_REF_H
#define AI_HINT_REF_H

#include <stddef.h>

struct pathfinding_data;
struct pathfinding_hint_data;

class c_hint_ref
{
public:
    short structure_bsp_index;
    short hint_index;

    __forceinline void clear()
    {
        structure_bsp_index = -1;
        hint_index = -1;
    }

    __forceinline bool operator==(const c_hint_ref &other) const
    {
        return structure_bsp_index == other.structure_bsp_index && hint_index == other.hint_index;
    }

    __forceinline struct pathfinding_data *pathfinding_data()
    {
        struct pathfinding_data *pathfinding_data_get(short structure_bsp_index);
        return pathfinding_data_get(structure_bsp_index);
    }

    bool valid() const;

    // Its body waits for the shared pathfinding_hint_data definition.
    struct pathfinding_hint_data *get_hint();

    __forceinline void set(short bsp_index, short index)
    {
        structure_bsp_index = bsp_index;
        hint_index = index;
    }
};

static_assert(sizeof(c_hint_ref) == 4, "hint_ref_size");
static_assert(__alignof(c_hint_ref) == 2, "hint_ref_alignment");
static_assert((offsetof(c_hint_ref, hint_index)) == 2, "hint_ref_hint_offset");

#endif // AI_HINT_REF_H
