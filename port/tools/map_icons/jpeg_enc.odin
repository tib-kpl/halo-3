package main

// Pure-Odin baseline 4:4:4 JPEG encoder (Annex K standard Huffman tables, FDCT, quality 1..100).
// Produces standard baseline JFIF files readable by d3dx_decode and every JPEG decoder.

import "core:math"
import "core:os"

@(private = "file")
STD_LUMA_Q := [64]u8{
	16, 11, 10, 16, 24, 40, 51, 61,
	12, 12, 14, 19, 26, 58, 60, 55,
	14, 13, 16, 24, 40, 57, 69, 56,
	14, 17, 22, 29, 51, 87, 80, 62,
	18, 22, 37, 56, 68, 109, 103, 77,
	24, 35, 55, 64, 81, 104, 113, 92,
	49, 64, 78, 87, 103, 121, 120, 101,
	72, 92, 95, 98, 112, 100, 103, 99,
}

@(private = "file")
STD_CHROMA_Q := [64]u8{
	17, 18, 24, 47, 99, 99, 99, 99,
	18, 21, 26, 66, 99, 99, 99, 99,
	24, 26, 56, 99, 99, 99, 99, 99,
	47, 66, 99, 99, 99, 99, 99, 99,
	99, 99, 99, 99, 99, 99, 99, 99,
	99, 99, 99, 99, 99, 99, 99, 99,
	99, 99, 99, 99, 99, 99, 99, 99,
	99, 99, 99, 99, 99, 99, 99, 99,
}

@(private = "file")
ZIGZAG := [64]u8{
	0, 1, 8, 16, 9, 2, 3, 10,
	17, 24, 32, 25, 18, 11, 4, 5,
	12, 19, 26, 33, 40, 48, 41, 34,
	27, 20, 13, 6, 7, 14, 21, 28,
	35, 42, 49, 56, 57, 50, 43, 36,
	29, 22, 15, 23, 30, 37, 44, 51,
	58, 59, 52, 45, 38, 31, 39, 46,
	53, 60, 61, 54, 47, 55, 62, 63,
}

@(private = "file")
DC_Y_BITS := [16]u8{0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0}
@(private = "file")
DC_Y_VALS := [12]u8{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11}
@(private = "file")
DC_C_BITS := [16]u8{0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0}
@(private = "file")
DC_C_VALS := [12]u8{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11}

@(private = "file")
AC_Y_BITS := [16]u8{0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d}
@(private = "file")
AC_Y_VALS := [162]u8{
	0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
	0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0,
	0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28,
	0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
	0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
	0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
	0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7,
	0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5,
	0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
	0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
	0xf9, 0xfa,
}

@(private = "file")
AC_C_BITS := [16]u8{0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77}
@(private = "file")
AC_C_VALS := [162]u8{
	0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
	0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0,
	0x15, 0x62, 0x72, 0xd1, 0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26,
	0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
	0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
	0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
	0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5,
	0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
	0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
	0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
	0xf9, 0xfa,
}

@(private = "file")
HuffCode :: struct { code: u16, bits: u8 }

@(private = "file")
build_huff :: proc(bits: [16]u8, vals: []u8) -> [256]HuffCode {
	tbl: [256]HuffCode
	code: u16 = 0
	vi := 0
	for l := 1; l <= 16; l += 1 {
		for _ in 0 ..< int(bits[l - 1]) {
			tbl[vals[vi]] = HuffCode{code, u8(l)}
			code += 1
			vi += 1
		}
		code <<= 1
	}
	return tbl
}

@(private = "file")
BitWriter :: struct {
	out:  ^[dynamic]u8,
	buf:  u32,
	bits: u32,
}

@(private = "file")
bw_put :: proc(bw: ^BitWriter, code: u32, nbits: u32) {
	bw.buf = (bw.buf << nbits) | (code & ((u32(1) << nbits) - 1))
	bw.bits += nbits
	for bw.bits >= 8 {
		bw.bits -= 8
		b := u8((bw.buf >> bw.bits) & 0xff)
		append(bw.out, b)
		if b == 0xff do append(bw.out, 0x00)
	}
}

@(private = "file")
bw_flush :: proc(bw: ^BitWriter) {
	if bw.bits > 0 {
		bw_put(bw, (u32(1) << (8 - bw.bits)) - 1, 8 - bw.bits)
	}
}

@(private = "file")
val_bits :: proc(v: int) -> (u32, u32) {
	if v == 0 do return 0, 0
	av := v if v > 0 else -v
	nb := u32(0)
	for tmp := av; tmp > 0; tmp >>= 1 do nb += 1
	code := u32(v) if v > 0 else u32(v + (1 << nb) - 1)
	return code, nb
}

@(private = "file")
fdct_8x8 :: proc(src: [64]f64, cos_tbl: ^[8][8]f64) -> [64]f64 {
	tmp: [64]f64
	out: [64]f64
	for y in 0 ..< 8 {
		for u in 0 ..< 8 {
			s := 0.0
			for x in 0 ..< 8 do s += src[y*8 + x] * cos_tbl[u][x]
			tmp[y*8 + u] = s * (0.35355339059327376 if u == 0 else 0.5)
		}
	}
	for u in 0 ..< 8 {
		for v in 0 ..< 8 {
			s := 0.0
			for y in 0 ..< 8 do s += tmp[y*8 + u] * cos_tbl[v][y]
			out[v*8 + u] = s * (0.35355339059327376 if v == 0 else 0.5)
		}
	}
	return out
}

write_jpeg_rgb :: proc(path: string, w, h: int, rgb: []u8, quality := 95) -> bool {
	q := clamp(quality, 1, 100)
	scale := (5000 / q) if q < 50 else (200 - q * 2)
	yq, cq: [64]u8
	for i in 0 ..< 64 {
		yv := (int(STD_LUMA_Q[ZIGZAG[i]]) * scale + 50) / 100
		cv := (int(STD_CHROMA_Q[ZIGZAG[i]]) * scale + 50) / 100
		yq[i] = u8(clamp(yv, 1, 255))
		cq[i] = u8(clamp(cv, 1, 255))
	}

	cos_tbl: [8][8]f64
	for u in 0 ..< 8 {
		for x in 0 ..< 8 {
			cos_tbl[u][x] = math.cos(f64(2*x + 1) * f64(u) * math.PI / 16.0)
		}
	}

	dc_y := build_huff(DC_Y_BITS, DC_Y_VALS[:])
	dc_c := build_huff(DC_C_BITS, DC_C_VALS[:])
	ac_y := build_huff(AC_Y_BITS, AC_Y_VALS[:])
	ac_c := build_huff(AC_C_BITS, AC_C_VALS[:])

	out := make([dynamic]u8, 0, w * h)
	defer delete(out)

	// SOI + APP0 (JFIF)
	append(&out, 0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0, 1, 1, 0, 0, 1, 0, 1, 0, 0)
	// DQT Y & C
	append(&out, 0xFF, 0xDB, 0x00, 67, 0); append(&out, ..yq[:])
	append(&out, 0xFF, 0xDB, 0x00, 67, 1); append(&out, ..cq[:])
	// SOF0 (8-bit, 3 components, 4:4:4 sampling 0x11)
	append(&out, 0xFF, 0xC0, 0x00, 17, 8, u8(h >> 8), u8(h & 0xff), u8(w >> 8), u8(w & 0xff), 3,
		1, 0x11, 0,
		2, 0x11, 1,
		3, 0x11, 1)
	// DHT tables
	emit_dht :: proc(out: ^[dynamic]u8, cls_id: u8, bits: [16]u8, vals: []u8) {
		b := bits
		l := 2 + 1 + 16 + len(vals)
		append(out, 0xFF, 0xC4, u8(l >> 8), u8(l & 0xff), cls_id)
		append(out, ..b[:])
		append(out, ..vals)
	}
	emit_dht(&out, 0x00, DC_Y_BITS, DC_Y_VALS[:])
	emit_dht(&out, 0x10, AC_Y_BITS, AC_Y_VALS[:])
	emit_dht(&out, 0x01, DC_C_BITS, DC_C_VALS[:])
	emit_dht(&out, 0x11, AC_C_BITS, AC_C_VALS[:])
	// SOS
	append(&out, 0xFF, 0xDA, 0x00, 12, 3, 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0)

	bw := BitWriter{out = &out}
	encode_block :: proc(bw: ^BitWriter, blk: [64]f64, qtbl: [64]u8, dc_t, ac_t: ^[256]HuffCode, prev_dc: ^int, cos_tbl: ^[8][8]f64) {
		dct := fdct_8x8(blk, cos_tbl)
		zz: [64]int
		for i in 0 ..< 64 {
			zz[i] = int(math.round(dct[ZIGZAG[i]] / f64(qtbl[i])))
		}
		diff := zz[0] - prev_dc^
		prev_dc^ = zz[0]
		code, nb := val_bits(diff)
		hc := dc_t[nb]
		bw_put(bw, u32(hc.code), u32(hc.bits))
		if nb > 0 do bw_put(bw, code, nb)

		last_nz := 63
		for last_nz > 0 && zz[last_nz] == 0 do last_nz -= 1
		zero_run := 0
		for i := 1; i <= last_nz; i += 1 {
			if zz[i] == 0 {
				zero_run += 1
				if zero_run == 16 {
					zrl := ac_t[0xF0]
					bw_put(bw, u32(zrl.code), u32(zrl.bits))
					zero_run = 0
				}
			} else {
				ac_code, ac_nb := val_bits(zz[i])
				sym := u8((zero_run << 4) | int(ac_nb))
				ahc := ac_t[sym]
				bw_put(bw, u32(ahc.code), u32(ahc.bits))
				bw_put(bw, ac_code, ac_nb)
				zero_run = 0
			}
		}
		if last_nz < 63 {
			eob := ac_t[0x00]
			bw_put(bw, u32(eob.code), u32(eob.bits))
		}
	}

	prev_y, prev_cb, prev_cr := 0, 0, 0
	for by := 0; by < h; by += 8 {
		for bx := 0; bx < w; bx += 8 {
			yb, cbb, crb: [64]f64
			for dy in 0 ..< 8 {
				sy := min(by + dy, h - 1)
				for dx in 0 ..< 8 {
					sx := min(bx + dx, w - 1)
					off := (sy * w + sx) * 3
					r, g, b := f64(rgb[off]), f64(rgb[off + 1]), f64(rgb[off + 2])
					idx := dy * 8 + dx
					yb[idx]  =  0.299*r + 0.587*g + 0.114*b - 128.0
					cbb[idx] = -0.168736*r - 0.331264*g + 0.5*b
					crb[idx] =  0.5*r - 0.418688*g - 0.081312*b
				}
			}
			encode_block(&bw, yb, yq, &dc_y, &ac_y, &prev_y, &cos_tbl)
			encode_block(&bw, cbb, cq, &dc_c, &ac_c, &prev_cb, &cos_tbl)
			encode_block(&bw, crb, cq, &dc_c, &ac_c, &prev_cr, &cos_tbl)
		}
	}
	bw_flush(&bw)
	append(&out, 0xFF, 0xD9)
	return os.write_entire_file(path, out[:]) == nil
}
