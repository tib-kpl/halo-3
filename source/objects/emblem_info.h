#ifndef OBJECTS_EMBLEM_INFO_H
#define OBJECTS_EMBLEM_INFO_H

// The emblem renderer's byte layout.
struct emblem_info
{
    unsigned char foreground_emblem, background_emblem, flags;
    signed char primary_color;
    signed char secondary_color;
    signed char background_color;
    // field with a halfword load, so it is a 2-byte scalar, not a byte array.
    short pad;
};

static_assert(sizeof(emblem_info) == 8, "emblem_info_size");

// Preview bytes written by emblem_set_render_constants_for_emblem, defined in
extern "C" emblem_info g_emblem_render_info;

#endif // OBJECTS_EMBLEM_INFO_H
