#ifndef SOUND_SOUND_IMPULSE_DEFINITION_H
#define SOUND_SOUND_IMPULSE_DEFINITION_H

#include <stddef.h>
#include "sound/sound_source_types.h"
#include "game/sound_tracking_data_types.h"

struct s_sound_effect_track_data
{
    long effect_index;
    const void *callback;
};

enum e_sound_impulse_flags
{
    _sound_impulse_datum_flags_valid_bit = 1,
    _sound_impulse_object_valid_bit = 3,
    _sound_impulse_controller_valid_bit = 4,
    _sound_impulse_callbacks_valid_bit = 5,
    _sound_impulse_hardware_voice_valid_bit = 6,
    _sound_impulse_gain_valid_bit = 7,
    _sound_impulse_playback_index_valid_bit = 8,
    _sound_impulse_voice_state_valid_bit = 9,
    _sound_impulse_permutation_valid_bit = 10,
    _sound_impulse_skip_listener_check_bit = 11,
};

struct s_sound_impulse_definition
{
    unsigned long flags;
    unsigned long playback_flags;
    unsigned long datum_flags;
    s_sound_source source;
    long object_index;
    long controller_index;
    const void *callbacks;
    union
    {
#ifdef HALO3_64BIT
        char event_parameters[56];
#else
        char event_parameters[48];
#endif
        struct
        {
            s_sound_tracking_data tracking_data;
            s_sound_effect_track_data track_data;
        };
    };
    short event_size;
    short hardware_voice;
    signed char voice_state;
    real_decibel gain;
    long playback_index;
    short pitch_range;
    short permutation;
};

static_assert(sizeof(void *) != 4 || ((sizeof(s_sound_impulse_definition) == 0xa8)), "sound_impulse_definition_size");
static_assert(sizeof(void *) != 4 || ((offsetof(s_sound_impulse_definition, gain) == 0x9c)),
              "sound_impulse_gain_offset");
static_assert(sizeof(void *) != 4 || ((offsetof(s_sound_impulse_definition, track_data) == 0x8c)),
              "sound_impulse_track_data_offset");

#endif
