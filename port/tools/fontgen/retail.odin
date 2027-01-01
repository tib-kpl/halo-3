#+feature dynamic-literals
package main

import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:strings"

PAGE_SIZE :: 0x8000

RetailBitmap :: struct {
	advance: int,
	bearing: int,
	top:     int,
	width:   int,
	height:  int,
	alpha:   []u8, // width * height, 0..255
}

KernPair :: struct {
	left:  rune,
	right: rune,
}

Strike :: struct {
	name:    string,
	ascent:  f64,
	descent: f64,
	leading: f64,
	kerning: map[KernPair]int,
	glyphs:  map[rune]RetailBitmap,
}

decode_argb4444 :: proc(data: []u8, width, height: int, allocator := context.allocator) -> ([]u8, bool) {
	alpha_lut := [8]u16{}
	for v in 0 ..< 8 {
		alpha_lut[v] = u16(((v << 1) | (v & 1)) << 12)
	}
	tail := [8]int{0, 4, 3, 2, 5, 4, 3, 2}
	out := make([dynamic]u16, 0, width * height, context.temp_allocator)
	color: u16 = 0xfff
	i := 0
	for i < len(data) {
		b := data[i]
		i += 1
		tag := b >> 6
		if b == 0 {
			if i + 2 > len(data) do return nil, false
			lit, _ := endian.get_u16(data[i : i + 2], .Big)
			i += 2
			color = lit & 0xfff
			append(&out, lit)
		} else if tag < 2 {
			px := color | (0xf000 if tag != 0 else 0)
			for _ in 0 ..< int(b & 63) do append(&out, px)
		} else {
			append(&out, color | alpha_lut[(b >> 3) & 7])
			v := int(b & 7)
			if tag == 3 {
				append(&out, color | alpha_lut[v])
			} else {
				px := color | (0xf000 if (v >= 1 && v <= 3) else 0)
				for _ in 0 ..< tail[v] do append(&out, px)
			}
		}
	}
	if len(out) != width * height do return nil, false
	alpha := make([]u8, width * height, allocator)
	for px, idx in out {
		alpha[idx] = u8((px >> 12) * 17)
	}
	return alpha, true
}

read_retail_package :: proc(path: string, allocator := context.allocator) -> (map[string]Strike, string) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return nil, fmt.tprintf("cannot read %s: %v", path, err)
	if len(data) < 280 do return nil, "font_package.bin too short"
	version, _ := endian.get_u32(data[0:4], .Little)
	count, _ := endian.get_u32(data[4:8], .Little)
	header, _ := endian.get_u32(data[264:268], .Little)
	span, _ := endian.get_u32(data[268:272], .Little)
	ranges, _ := endian.get_u32(data[272:276], .Little)
	pages, _ := endian.get_u32(data[276:280], .Little)
	if version != 0xc0000003 || count < 1 || count > 16 || len(data) != int(pages + 1) * PAGE_SIZE {
		return nil, "unsupported font package header"
	}
	_ = header; _ = span; _ = ranges

	fonts := make([dynamic]Strike, count, allocator)
	page_first := make([]int, count, context.temp_allocator)
	page_end := make([]int, count, context.temp_allocator)

	for i in 0 ..< int(count) {
		base := 8 + i * 12
		h, _ := endian.get_u32(data[base : base + 4], .Little)
		first_p, _ := endian.get_i16(data[base + 8 : base + 10], .Little)
		npage, _ := endian.get_i16(data[base + 10 : base + 12], .Little)
		magic, _ := endian.get_u32(data[h : h + 4], .Little)
		if magic != 0xf0000005 do return nil, fmt.tprintf("bad strike magic at %d", i)
		raw_name := data[h + 4 : h + 36]
		z := 0
		for z < len(raw_name) && raw_name[z] != 0 do z += 1
		sname := strings.clone(string(raw_name[:z]), allocator)
		asc, _ := endian.get_i16(data[h + 36 : h + 38], .Little)
		desc, _ := endian.get_i16(data[h + 38 : h + 40], .Little)
		lead, _ := endian.get_i16(data[h + 40 : h + 42], .Little)
		koff, _ := endian.get_u32(data[h + 44 : h + 48], .Little)
		kn, _ := endian.get_u32(data[h + 48 : h + 52], .Little)

		starts: [257]int
		for c in 0 ..< 256 do starts[c] = int(data[int(h) + 52 + c])
		starts[256] = int(kn)
		kerning := make(map[KernPair]int, 64, allocator)
		for left in 0 ..< 256 {
			for j := starts[left]; j < starts[left + 1]; j += 1 {
				off := int(h) + int(koff) + 2 * j
				right := data[off]
				kv := i8(data[off + 1])
				kp := KernPair{rune(left), rune(right)}
				if kp not_in kerning do kerning[kp] = int(kv)
			}
		}
		fonts[i] = Strike{
			name    = sname,
			ascent  = f64(asc),
			descent = f64(desc),
			leading = f64(lead),
			kerning = kerning,
			glyphs  = make(map[rune]RetailBitmap, 256, allocator),
		}
		page_first[i] = int(first_p)
		page_end[i] = int(first_p) + int(npage)
	}

	for p in 0 ..< int(pages) {
		page := data[(p + 1) * PAGE_SIZE : (p + 2) * PAGE_SIZE]
		entries, _ := endian.get_u16(page[0:2], .Little)
		n, _ := endian.get_u16(page[2:4], .Little)
		pixels, _ := endian.get_u16(page[4:6], .Little)
		used, _ := endian.get_u16(page[6:8], .Little)
		_ = pixels; _ = used
		for j in 0 ..< int(n) {
			eb := int(entries) + 8 * j
			cp, _ := endian.get_u16(page[eb : eb + 2], .Little)
			fi, _ := endian.get_u16(page[eb + 2 : eb + 4], .Little)
			off, _ := endian.get_u32(page[eb + 4 : eb + 8], .Little)
			if int(fi) >= len(fonts) || p < page_first[fi] || p >= page_end[fi] {
				return nil, "bad page glyph font index"
			}
			adv, _ := endian.get_i16(page[off : off + 2], .Little)
			packed, _ := endian.get_u16(page[off + 2 : off + 4], .Little)
			w, _ := endian.get_i16(page[off + 4 : off + 6], .Little)
			h, _ := endian.get_i16(page[off + 6 : off + 8], .Little)
			bearing, _ := endian.get_i16(page[off + 8 : off + 10], .Little)
			top, _ := endian.get_i16(page[off + 10 : off + 12], .Little)
			alpha, ok := decode_argb4444(page[int(off) + 12 : int(off) + 12 + int(packed)], int(w), int(h), allocator)
			if !ok do return nil, fmt.tprintf("decode_argb4444 failed for U+%04X", cp)
			fonts[fi].glyphs[rune(cp)] = RetailBitmap{
				advance = int(adv),
				bearing = int(bearing),
				top     = int(top),
				width   = int(w),
				height  = int(h),
				alpha   = alpha,
			}
		}
	}

	out := make(map[string]Strike, len(fonts), allocator)
	for f in fonts {
		out[f.name] = f
	}
	return out, ""
}
