#include "tag_files/tag_groups.h"
#include "interface/chud/chud_definitions.h"
#include "interface/chud/chud_draw_types.h"

enum e_chud_animation_flags
{
    _chud_animation_flag_looping = 2,
    _chud_animation_flag_ping_pong = 4
};

long s_chud_widget_animation_data::compute_type_duration_msec(long animation_index, bool looping)
{
    int duration_msec = 0;
    int handle = animations[animation_index].animation.index;
    if (handle != -1)
    {
        s_chud_animation_definition *definition = (s_chud_animation_definition *)tag_get('chad', handle);
        duration_msec = definition->period_msec;
        if (looping && !(definition->flags & _chud_animation_flag_looping) &&
            !(definition->flags & _chud_animation_flag_ping_pong))
            duration_msec = -1;
        if (!looping && ((definition->flags & _chud_animation_flag_looping) ||
                         (definition->flags & _chud_animation_flag_ping_pong)))
            duration_msec = -1;
    }
    return duration_msec;
}

static __forceinline long chud_animation_duration(s_chud_widget_animation_data *anim, long index, bool unused)
{
    if (anim)
        return anim->compute_type_duration_msec(index, unused);
    return 0;
}
long s_chud_widget_base::compute_state_duration_msec(long state, bool unused)
{
    s_chud_widget_animation_data *anim = animations.count ? (s_chud_widget_animation_data *)animations.address : 0;
    long result = 0;
    switch (state)
    {
    case _chud_widget_state_off:
        result = -1;
        break;
    case _chud_widget_state_initializing:
        result = chud_animation_duration(anim, 0, unused);
        break;
    case _chud_widget_state_active:
        result = anim ? anim->compute_type_duration_msec(1, unused) : -1;
        break;
    case _chud_widget_state_flashing:
        result = chud_animation_duration(anim, 2, unused);
        break;
    case _chud_widget_state_turning_on:
        result = chud_animation_duration(anim, 3, unused);
        break;
    case _chud_widget_state_turning_off:
        result = chud_animation_duration(anim, 4, unused);
        break;
    case _chud_widget_state_disabled:
        result = chud_animation_duration(anim, 5, unused);
        break;
    }
    return result;
}

void chud_animation_interpolate_reals(const float *a, const float *b, float t, float *out, long count)
{
    for (long i = 0; i < count; i++)
        out[i] = a[i] + (b[i] - a[i]) * t;
}
