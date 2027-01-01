#ifndef SOUND_SOUND_CLASS_DEFINITIONS_H
#define SOUND_SOUND_CLASS_DEFINITIONS_H

#include <stddef.h>

#include "sound/game_sound_definitions.h"

struct sound_class_ducker
{
    real_decibel gain_db;
    float fade_in_time;
    float hold_time;
    float fade_out_time;
};

// One sound class of the sound classes tag ('sncl', sound_classes::classes; 0x98 bytes).
// Gain, ducker and transmission fields are read by the sound manager.

enum e_sound_class_flags
{
    _sound_class_plays_during_pause_bit = 0,
    _sound_class_dry_stereo_mix_bit,
    _sound_class_no_object_obstruction_bit,
    _sound_class_use_center_speaker_unspatialized_bit,
    _sound_class_send_mono_to_lfe_bit,
    _sound_class_deterministic_bit,
    _sound_class_use_huge_transmission_bit,
    _sound_class_always_use_speakers_bit,
    _sound_class_dont_strip_from_mainmenu_bit,
    _sound_class_ignore_stereo_headroom_bit,
    _sound_class_loop_fade_out_linear_bit,
    _sound_class_stop_when_object_dies_bit,
    _sound_class_ignores_master_gain_bit,
    k_number_of_sound_class_flags
};

struct sound_class_definition
{
    short maximum_sounds_per_tag;
    short maximum_sounds_per_object;
    long preemption_time;
    unsigned short internal_flags;
    unsigned short flags; // bit 5: deterministic
    short priority;
    short cache_miss_mode;
    union
    {
        struct
        {
            real_decibel gain_db;
            float reserved14;
            float direct_lpf;
            float reverb_lpf;
        };
        float normal[4];
    };
    union
    {
        struct
        {
            real_decibel alternate_gain_db;
            float reserved24;
            float alternate_direct_lpf;
            float alternate_reverb_lpf;
        };
        float alternate[4];
    };
    real_decibel distance_offset;
    float silence_distance;
    float attack_distance;
    float minimum_distance;
    float maximum_distance;
    real_decibel scale_gain_lower;
    real_decibel scale_gain_upper;
    sound_class_ducker duckers[3];
    float environment_floor;
    float doppler;
    signed char stereo_playback_type;
    union
    {
        float transmission_multiplier;
        float exponent;
    };
    float direct_rate;
    float reverb_rate;
    float reserved94;

    __forceinline bool loop_fade_out_linear() const { return (flags & (1 << _sound_class_loop_fade_out_linear_bit)) != 0; }

    __forceinline bool is_deterministic() const
    {
        unsigned char result = (flags >> _sound_class_deterministic_bit) & 1;
        return result;
    }
};

static_assert(offsetof(sound_class_definition, scale_gain_lower) == 0x44, "sound_class_scale_gain_offset");
static_assert(offsetof(sound_class_definition, environment_floor) == 0x7c, "sound_class_environment_floor_offset");
static_assert(offsetof(sound_class_definition, reverb_rate) == 0x90, "sound_class_reverb_rate_offset");
static_assert(offsetof(sound_class_definition, silence_distance) == 0x34, "sound_class_silence_offset");
static_assert(offsetof(sound_class_definition, minimum_distance) == 0x3c, "sound_class_minimum_offset");
static_assert(offsetof(sound_class_definition, maximum_distance) == 0x40, "sound_class_maximum_offset");
static_assert(sizeof(sound_class_definition) == 0x98, "sound_class_definition_size");
static_assert(sizeof(sound_class_ducker) == 16, "sound_class_ducker_size");
static_assert(offsetof(sound_class_definition, duckers) == 0x4c, "sound_class_duckers_offset");
static_assert(offsetof(sound_class_definition, doppler) == 0x80, "sound_class_doppler_offset");
static_assert(offsetof(sound_class_definition, transmission_multiplier) == 0x88, "sound_class_transmission_offset");

#endif // SOUND_SOUND_CLASS_DEFINITIONS_H
