/* Derived from zlib 1.1.4 (uncompr.c, zlib.h).
   Copyright (C) 1995-2002 Jean-loup Gailly and Mark Adler

   This software is provided 'as-is', without any express or implied
   warranty.  In no event will the authors be held liable for any damages
   arising from the use of this software.

   Permission is granted to anyone to use this software for any purpose,
   including commercial applications, and to alter it and redistribute it
   freely, subject to the following restrictions:

   1. The origin of this software must not be misrepresented; you must not
      claim that you wrote the original software. If you use this software
      in a product, an acknowledgment in the product documentation would be
      appreciated but is not required.
   2. Altered source versions must be plainly marked as such, and must not be
      misrepresented as being the original software.
   3. This notice may not be removed or altered from any source distribution.

   Jean-loup Gailly        Mark Adler
   jloup@gzip.org          madler@alumni.caltech.edu

   Altered: subset of zlib 1.1.4 matching the Xbox 360 build. */

#include <string.h>
#include "zlib/zlib.h"
#include "zlib/blam_zlib_memory.h"

#define DEF_WBITS MAX_WBITS

extern "C" int uncompress2(Bytef *dest, uLongf *destLen, const Bytef *source, uLong sourceLen, alloc_func, free_func,
                           voidpf opaque)
{
    z_stream stream;
    int err;

    stream.next_in = (Bytef *)source;
    stream.avail_in = (uInt)sourceLen;
    /* Check for source > 64K on 16-bit machine: */
    if ((uLong)stream.avail_in != sourceLen)
        return Z_BUF_ERROR;

    stream.next_out = dest;
    stream.avail_out = (uInt)*destLen;
    if ((uLong)stream.avail_out != *destLen)
        return Z_BUF_ERROR;

    stream.zalloc = blam_zlib_malloc;
    stream.zfree = blam_zlib_free;
    stream.opaque = opaque;

    err = z_inflateInit2_(&stream, DEF_WBITS, ZLIB_VERSION, sizeof(z_stream));
    if (err != Z_OK)
        return err;

    err = z_inflate(&stream, Z_FINISH);
    if (err != Z_STREAM_END)
    {
        z_inflateEnd(&stream);
        return err == Z_OK ? Z_BUF_ERROR : err;
    }
    *destLen = stream.total_out;

    err = z_inflateEnd(&stream);
    return err;
}
