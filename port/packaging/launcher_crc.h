#pragma once

#include <stdint.h>
#include <stddef.h>

// Streaming IEEE CRC-32 for shader tables and ZIP entries.
static inline uint32_t launcher_crc32(uint32_t crc, const unsigned char *bytes, size_t count)
{
    static uint32_t table[256];
    if (!table[1]) {
        for (unsigned i = 0; i < 256; ++i) {
            uint32_t c = i;
            for (int bit = 0; bit < 8; ++bit)
                c = (c >> 1) ^ ((c & 1) ? 0xedb88320u : 0);
            table[i] = c;
        }
    }
    crc = ~crc;
    for (size_t i = 0; i < count; ++i)
        crc = table[(crc ^ bytes[i]) & 255] ^ (crc >> 8);
    return ~crc;
}
