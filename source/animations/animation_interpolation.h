#ifndef ANIMATIONS_ANIMATION_INTERPOLATION_H
#define ANIMATIONS_ANIMATION_INTERPOLATION_H

// Animation interpolation state; update, get_ratio, and set_status are defined out of line
// in source/animations/animation_interpolation.cpp.

template <long k_maximum_count> class c_static_flags;
struct real_orientation;

enum e_interpolation_type
{
    _interpolation_type_linear = 0,
    _interpolation_type_ease_in_ease_out = 1,
    _interpolation_type_ease_in_ease_out_heavy = 2,
    _interpolation_type_ease_out_quadratic = 3,
    _interpolation_type_ease_out_cubic = 4
};

class c_interpolator_control
{
public:
    __forceinline c_interpolator_control() : m_time(0.0f), m_duration(0.0f), m_interpolation_type(0), m_flags(0) {}

    bool update();
    void set_status(bool on, float duration);
    float get_ratio() const;
    void interpolate_node_orientations(long node_count, const c_static_flags<255> *node_mask,
                                       real_orientation *orientations, real_orientation *source_orientations) const;
    void approximate_interpolate_node_orientations(long node_count, const c_static_flags<255> *node_mask,
                                                   real_orientation *orientations,
                                                   real_orientation *source_orientations) const;

    // Inlined everywhere; no out-of-line copy.
    __forceinline bool enabled() const { return m_duration != 0.0f; }
    __forceinline bool finished() const { return (bool)((m_flags >> 1) & 1); }
    __forceinline bool interpolating_on() const { return enabled() && (m_flags & 1) != 0; }
    __forceinline bool interpolating_off() const { return enabled() && (m_flags & 1) == 0; }
    __forceinline float get_time_remaining() const
    {
        float result = 0.0f;
        if (enabled())
            result = (m_flags & 1) ? m_duration - m_time : m_time;
        return result;
    }
    __forceinline void disable()
    {
        m_time = 0.0f;
        m_duration = 0.0f;
        m_flags = 0;
    }
    __forceinline void set_interpolation_type(e_interpolation_type interpolation_type)
    {
        m_interpolation_type = (unsigned short)interpolation_type;
    }

    float m_time;
    float m_duration;
    unsigned short m_interpolation_type; // set_interpolation_type
    unsigned short m_flags; // bit 0 on, bit 1 finished
};
static_assert(sizeof(c_interpolator_control) == 12, "interpolator_control_size");

// Data defined in source/animations/animation_interpolation.cpp that other units use.

extern const float k_standard_interpolation_time;

#endif // ANIMATIONS_ANIMATION_INTERPOLATION_H
