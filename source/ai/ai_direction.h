#ifndef AI_AI_DIRECTION_H
#define AI_AI_DIRECTION_H

#include "ai/ai_point3d.h"
#include "math/real_math_globals.h"

enum e_ai_direction_mode;

enum e_ai_direction_type
{
    _ai_direction_type_none = -1,
    _ai_direction_type_movement = 0,
    _ai_direction_type_prop = 1,
    _ai_direction_type_target = 2,
    _ai_direction_type_point = 3,
    _ai_direction_type_ai_point = 4,
    _ai_direction_type_vector = 5,
    _ai_direction_type_danger = 6,
    _ai_direction_type_object = 7
};

// 20-byte AI direction: a type tag plus an object, point, or vector payload.
class c_ai_direction
{
public:
    union
    {
        long type;
        long m_type;
    };
    union
    {
        long object_index;
        long m_object_index;
        real_vector3d vector;
        real_point3d point;
        c_ai_point3d m_point;
    };

    __forceinline void clear()
    {
        type = _ai_direction_type_none;
        m_point.set((const real_point3d *)global_forward3d);
    } // Reset to invalid, facing forward.
    __forceinline bool valid() { return type != _ai_direction_type_none; }
    void flush_object(long object_index);
    bool get(long actor_index, e_ai_direction_mode mode, const real_point3d *point, real_vector3d *direction,
             bool *valid, real_point3d *result);

    __forceinline void to_movement() { type = _ai_direction_type_movement; }
    __forceinline void to_prop(long index)
    {
        type = _ai_direction_type_prop;
        object_index = index;
    }
    __forceinline void to_target() { type = _ai_direction_type_target; }
    __forceinline void to_point(const real_point3d *p)
    {
        type = _ai_direction_type_point;
        point = *p;
    }
    __forceinline void set_point(const real_point3d *p)
    {
        m_type = _ai_direction_type_point;
        m_point.point = *p;
    }
    __forceinline void to_vector(const real_vector3d *v)
    {
        type = _ai_direction_type_vector;
        vector = *v;
    }
    __forceinline void to_danger() { type = _ai_direction_type_danger; }
    __forceinline void to_object(long index)
    {
        type = _ai_direction_type_object;
        object_index = index;
    }
};

static_assert(sizeof(c_ai_direction) == 0x14, "ai_direction_size");

#endif // AI_AI_DIRECTION_H
