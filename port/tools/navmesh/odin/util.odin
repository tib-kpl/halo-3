package navmesh

import "core:encoding/endian"
import "core:encoding/json"
import "core:hash"
import "core:os"
import "core:path/filepath"

pjoin :: proc(parts: []string, allocator := context.allocator) -> string {
	s, _ := filepath.join(parts, allocator)
	return s
}

j_obj :: proc(v: json.Value) -> (json.Object, bool) {
	if v == nil do return nil, false
	o, ok := v.(json.Object)
	return o, ok
}

j_get :: proc(v: json.Value, keys: ..string) -> (json.Value, bool) {
	cur := v
	for k in keys {
		o, ok := cur.(json.Object)
		if !ok do return nil, false
		next, exists := o[k]
		if !exists do return nil, false
		cur = next
	}
	return cur, true
}

j_int :: proc(v: json.Value, def: i64 = 0) -> i64 {
	#partial switch val in v {
	case json.Integer: return val
	case json.Float:   return i64(val)
	case json.Boolean: return 1 if val else 0
	}
	return def
}

// Pure-Odin PNG writer (RFC 1950 zlib + RFC 1951 stored DEFLATE blocks).

@(private)
png_adler32 :: proc(data: []u8) -> u32 {
	a: u32 = 1
	b: u32 = 0
	MOD :: u32(65521)
	for x in data {
		a = (a + u32(x)) % MOD
		b = (b + a) % MOD
	}
	return (b << 16) | a
}

@(private)
png_append_u32_be :: proc(buf: ^[dynamic]u8, v: u32) {
	b: [4]u8
	endian.put_u32(b[:], .Big, v)
	append(buf, b[0], b[1], b[2], b[3])
}

@(private)
png_append_chunk :: proc(out: ^[dynamic]u8, tag: [4]u8, payload: []u8) {
	png_append_u32_be(out, u32(len(payload)))
	crc_start := len(out)
	append(out, tag[0], tag[1], tag[2], tag[3])
	append(out, ..payload)
	crc := hash.crc32(out[crc_start:])
	png_append_u32_be(out, crc)
}

@(private)
png_zlib_store :: proc(raw: []u8, allocator := context.allocator) -> []u8 {
	out := make([dynamic]u8, 0, len(raw) + (len(raw) / 65535 + 2) * 5 + 16, allocator)
	append(&out, 0x78, 0x01)
	pos := 0
	for pos < len(raw) || (pos == 0 && len(raw) == 0) {
		rem := len(raw) - pos
		blk := min(rem, 65535)
		final_b: u8 = 1 if (pos + blk >= len(raw)) else 0
		append(&out, final_b)
		l := u16(blk)
		nl := ~l
		append(&out, u8(l & 0xff), u8(l >> 8), u8(nl & 0xff), u8(nl >> 8))
		if blk > 0 {
			append(&out, ..raw[pos : pos + blk])
		}
		pos += blk
		if len(raw) == 0 do break
	}
	png_append_u32_be(&out, png_adler32(raw))
	return out[:]
}

write_png :: proc(path: string, w, h, channels: int, pixels: []u8) -> bool {
	if w <= 0 || h <= 0 || (channels != 3 && channels != 4) do return false
	stride := w * channels
	if len(pixels) < stride * h do return false

	raw := make([]u8, (stride + 1) * h, context.temp_allocator)
	for y := 0; y < h; y += 1 {
		dst := y * (stride + 1)
		raw[dst] = 0
		copy(raw[dst + 1 : dst + 1 + stride], pixels[y * stride : (y + 1) * stride])
	}

	zdata := png_zlib_store(raw, context.temp_allocator)

	out := make([dynamic]u8, 0, len(zdata) + 128, context.temp_allocator)
	sig := [8]u8{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}
	append(&out, ..sig[:])

	ihdr: [13]u8
	endian.put_u32(ihdr[0:4], .Big, u32(w))
	endian.put_u32(ihdr[4:8], .Big, u32(h))
	ihdr[8] = 8
	ihdr[9] = 2 if channels == 3 else 6
	png_append_chunk(&out, {'I', 'H', 'D', 'R'}, ihdr[:])
	png_append_chunk(&out, {'I', 'D', 'A', 'T'}, zdata)
	png_append_chunk(&out, {'I', 'E', 'N', 'D'}, nil)
	return os.write_entire_file(path, out[:]) == nil
}
