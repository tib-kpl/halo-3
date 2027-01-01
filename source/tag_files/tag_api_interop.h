#ifndef TAG_FILES_TAG_API_INTEROP_H
#define TAG_FILES_TAG_API_INTEROP_H

#include "tag_files/tag_types.h"

// Tag interop descriptor and data address pair.
struct s_tag_interop
{
    TAG_POINTER(void) descriptor;
    TAG_POINTER(void) address;
};

static_assert(sizeof(s_tag_interop) == 8, "tag_interop_size");

#endif // TAG_FILES_TAG_API_INTEROP_H
