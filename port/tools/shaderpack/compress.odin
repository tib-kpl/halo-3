package main

import "vendor:zlib"

EMBEDDED_TOOL :: #config(HALO3_EMBEDDED_TOOL, false)

when EMBEDDED_TOOL {
	foreign {
		port_tool_zlib_compress :: proc "c" (src: rawptr, src_len: u32, dst: rawptr, dst_len: ^u32) -> i32 ---
	}
}

pack_compress :: proc(code: []u8) -> []u8 {
	when EMBEDDED_TOOL {
		// Upper bound for zlib-wrapped deflate (matches compressBound).
		bound := u32(len(code)) + (u32(len(code)) >> 12) + (u32(len(code)) >> 14) + (u32(len(code)) >> 25) + 64
		out := make([]u8, int(bound))
		out_len := bound
		if port_tool_zlib_compress(raw_data(code), u32(len(code)), raw_data(out), &out_len) != 0 {
			fail("zlib compress failed")
		}
		return out[:int(out_len)]
	} else {
		bound := zlib.compressBound(zlib.uLong(len(code)))
		out := make([]u8, int(bound))
		out_len := zlib.uLongf(bound)
		if zlib.compress2(raw_data(out), &out_len, raw_data(code), zlib.uLong(len(code)), 9) != zlib.OK {
			fail("zlib compress2 failed")
		}
		return out[:int(out_len)]
	}
}
