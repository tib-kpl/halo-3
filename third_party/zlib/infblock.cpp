/* Derived from zlib 1.1.4 (infblock.c, infutil.h, zlib.h).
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

#include "zlib/infutil.h"
enum
{
    MODE_TYPE = 0,
    MODE_BTREE = 4,
    MODE_DTREE = 5,
    MODE_CODES = 6
};
#define FREE_BLOCK(stream, address) (*((stream)->zfree))((stream)->opaque, (void *)(address))

extern "C"
{
    void inflate_blocks_reset(inflate_blocks_state *blocks, z_stream *stream, unsigned long *saved_check)
    {
        if (saved_check != 0)
            *saved_check = blocks->check;
        if (blocks->mode == MODE_BTREE || blocks->mode == MODE_DTREE)
            FREE_BLOCK(stream, blocks->sub.trees.blens);
        if (blocks->mode == MODE_CODES)
            FREE_BLOCK(stream, blocks->sub.decode.codes);
        blocks->mode = MODE_TYPE;
        blocks->bitk = 0;
        blocks->bitb = 0;
        blocks->read = blocks->write = blocks->window;
        if (blocks->checkfn != 0)
            stream->adler = blocks->check = (*blocks->checkfn)(0, 0, 0);
    }
}
