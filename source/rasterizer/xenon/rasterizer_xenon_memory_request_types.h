#ifndef RASTERIZER_XENON_RASTERIZER_XENON_MEMORY_REQUEST_TYPES_H
#define RASTERIZER_XENON_RASTERIZER_XENON_MEMORY_REQUEST_TYPES_H

struct s_rasterizer_xenon_memory_request
{
    unsigned long data_low;
    unsigned long data_high;
    long pad;
    // the console allocates these from the most significant bit (type in
    // bits 31..26, shared_type 25..23: render_method_submit.cpp reads it as (flags >> 23) & 7 through
    // s_rasterizer_entry); x86 allocates from the least, so clang declares them in reverse.
    unsigned long staged_constant_count : 8;
    unsigned long stage : 13;
    unsigned long has_animated_state : 1;
    unsigned long has_dynamic_textures : 1;
    unsigned long shared_type : 3;
    unsigned long type : 6;
    unsigned short first_entry;
    unsigned short entry_count;
};

#endif // RASTERIZER_XENON_RASTERIZER_XENON_MEMORY_REQUEST_TYPES_H
