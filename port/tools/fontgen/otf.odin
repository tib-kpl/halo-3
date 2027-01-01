#+feature dynamic-literals
package main

import "core:encoding/endian"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"

PrivateDict :: struct {
	blue_values: []int,
	other_blues: []int,
	std_hw:      int,
	std_vw:      int,
	blue_scale:  f64,
	blue_shift:  int,
	blue_fuzz:   int,
}

FontDesign :: struct {
	order:            [dynamic]string,
	glyphs:           map[string][dynamic]Contour,
	widths:           map[string]int,
	cmap:             map[rune]string,
	kerning:          map[KernPair]int,
	ascent:           f64,
	descent:          f64,
	family:           string,
	private:          PrivateDict,
	cap:              f64,
	x_height:         f64,
	horizontal_hints: bool,
}

// Big-endian binary append helpers
put_u8 :: proc(b: ^[dynamic]u8, v: u8) { append(b, v) }
put_u16be :: proc(b: ^[dynamic]u8, v: u16) {
	t: [2]u8
	endian.put_u16(t[:], .Big, v)
	append(b, ..t[:])
}
put_i16be :: proc(b: ^[dynamic]u8, v: i16) { put_u16be(b, transmute(u16)v) }
put_u32be :: proc(b: ^[dynamic]u8, v: u32) {
	t: [4]u8
	endian.put_u32(t[:], .Big, v)
	append(b, ..t[:])
}
put_i32be :: proc(b: ^[dynamic]u8, v: i32) { put_u32be(b, transmute(u32)v) }
put_u64be :: proc(b: ^[dynamic]u8, v: u64) {
	t: [8]u8
	endian.put_u64(t[:], .Big, v)
	append(b, ..t[:])
}

// CFF DICT integer/float encoding
cff_dict_int :: proc(b: ^[dynamic]u8, v: int) {
	if v >= -107 && v <= 107 {
		put_u8(b, u8(v + 139))
	} else if v >= 108 && v <= 1131 {
		v2 := v - 108
		put_u8(b, u8((v2 >> 8) + 247))
		put_u8(b, u8(v2 & 0xff))
	} else if v >= -1131 && v <= -108 {
		v2 := -v - 108
		put_u8(b, u8((v2 >> 8) + 251))
		put_u8(b, u8(v2 & 0xff))
	} else if v >= -32768 && v <= 32767 {
		put_u8(b, 28)
		put_i16be(b, i16(v))
	} else {
		put_u8(b, 29)
		put_i32be(b, i32(v))
	}
}

cff_dict_int32 :: proc(b: ^[dynamic]u8, v: int) {
	put_u8(b, 29)
	put_i32be(b, i32(v))
}

cff_dict_real :: proc(b: ^[dynamic]u8, v: f64) {
	s := fmt.tprintf("%.10g", v)
	put_u8(b, 30)
	nibbles := make([dynamic]u8, 0, len(s) + 2, context.temp_allocator)
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		if c >= '0' && c <= '9' {
			append(&nibbles, c - '0')
		} else if c == '.' {
			append(&nibbles, 0xa)
		} else if c == '-' {
			append(&nibbles, 0xe)
		} else if c == 'e' || c == 'E' {
			if i + 1 < len(s) && s[i + 1] == '-' {
				append(&nibbles, 0xc)
				i += 1
			} else {
				append(&nibbles, 0xb)
				if i + 1 < len(s) && s[i + 1] == '+' do i += 1
			}
		}
	}
	append(&nibbles, 0xf)
	if len(nibbles) % 2 != 0 do append(&nibbles, 0xf)
	for i := 0; i < len(nibbles); i += 2 {
		put_u8(b, (nibbles[i] << 4) | nibbles[i + 1])
	}
}

cff_dict_delta :: proc(b: ^[dynamic]u8, vals: []int) {
	prev := 0
	for v in vals {
		cff_dict_int(b, v - prev)
		prev = v
	}
}

cff_index :: proc(items: [][]u8, allocator := context.temp_allocator) -> [dynamic]u8 {
	out := make([dynamic]u8, 0, 64, allocator)
	put_u16be(&out, u16(len(items)))
	if len(items) == 0 do return out
	total := 1
	for it in items do total += len(it)
	off_size: u8 = 1
	if total > 0xffffff { off_size = 4 } else if total > 0xffff { off_size = 3 } else if total > 0xff { off_size = 2 }
	put_u8(&out, off_size)
	emit_off :: proc(out: ^[dynamic]u8, off: int, sz: u8) {
		switch sz {
		case 1: put_u8(out, u8(off))
		case 2: put_u16be(out, u16(off))
		case 3:
			put_u8(out, u8((off >> 16) & 0xff))
			put_u8(out, u8((off >> 8) & 0xff))
			put_u8(out, u8(off & 0xff))
		case 4: put_u32be(out, u32(off))
		}
	}
	off := 1
	emit_off(&out, off, off_size)
	for it in items {
		off += len(it)
		emit_off(&out, off, off_size)
	}
	for it in items do append(&out, ..it)
	return out
}

// Type 2 CharString operand encoding (exact integer or 16.16 fixed-point)
t2_num :: proc(b: ^[dynamic]u8, v: f64) {
	iv := int(math.round(v))
	if math.abs(v - f64(iv)) < 1e-6 {
		if iv >= -107 && iv <= 107 {
			put_u8(b, u8(iv + 139))
		} else if iv >= 108 && iv <= 1131 {
			v2 := iv - 108
			put_u8(b, u8((v2 >> 8) + 247))
			put_u8(b, u8(v2 & 0xff))
		} else if iv >= -1131 && iv <= -108 {
			v2 := -iv - 108
			put_u8(b, u8((v2 >> 8) + 251))
			put_u8(b, u8(v2 & 0xff))
		} else if iv >= -32768 && iv <= 32767 {
			put_u8(b, 28)
			put_i16be(b, i16(iv))
		} else {
			put_u8(b, 255)
			put_i32be(b, i32(iv << 16))
		}
	} else {
		fx := i32(math.round(v * 65536.0))
		put_u8(b, 255)
		put_i32be(b, fx)
	}
}

stem_hints :: proc(cs: []Contour, axis: int, priv: PrivateDict, allocator := context.temp_allocator) -> [dynamic]int {
	Edge :: struct { pos, a, b: f64 }
	edges := make([dynamic]Edge, 0, 32, context.temp_allocator)
	for c in cs {
		for s in c {
			if s.n != 2 do continue
			a, b := s.pts[0], s.pts[1]
			if math.abs(a[axis] - b[axis]) < 0.001 {
				append(&edges, Edge{a[axis], a[1 - axis], b[1 - axis]})
			}
		}
	}
	Cand :: struct { ov: f64, lo, hi: int }
	cands := make([dynamic]Cand, 0, 32, context.temp_allocator)
	for e1 in edges {
		for e2 in edges {
			if (e1.b - e1.a) * (e2.a - e2.b) <= 0 || ((e1.b > e1.a) != (axis != 0)) do continue
			w := e2.pos - e1.pos
			ov := min(max(e1.a, e1.b), max(e2.a, e2.b)) - max(min(e1.a, e1.b), min(e2.a, e2.b))
			if w >= 1.25 && w <= 4.5 && ov >= 1.0 {
				append(&cands, Cand{ov, int(math.round(e1.pos * UNIT)), int(math.round(e2.pos * UNIT))})
			}
		}
	}
	slice.sort_by(cands[:], proc(a, b: Cand) -> bool {
		if a.ov != b.ov do return a.ov > b.ov
		if a.lo != b.lo do return a.lo > b.lo
		return a.hi > b.hi
	})
	Pair :: struct { lo, hi: int }
	stems := make([dynamic]Pair, 0, 16, context.temp_allocator)
	for cd in cands {
		ok := true
		for st in stems {
			if !(cd.hi < st.lo || cd.lo > st.hi) { ok = false; break }
		}
		if ok do append(&stems, Pair{cd.lo, cd.hi})
	}
	if axis == 1 {
		near_zone :: proc(edge: int, zones: [][2]int, fuzz: int) -> bool {
			for z in zones {
				if z[0] - fuzz <= edge && edge <= z[1] + fuzz do return true
			}
			return false
		}
		bottoms := make([dynamic][2]int, 0, 4, context.temp_allocator)
		tops := make([dynamic][2]int, 0, 4, context.temp_allocator)
		if len(priv.other_blues) >= 2 do append(&bottoms, [2]int{priv.other_blues[0], priv.other_blues[1]})
		if len(priv.blue_values) >= 2 do append(&bottoms, [2]int{priv.blue_values[0], priv.blue_values[1]})
		if len(priv.blue_values) >= 4 do append(&tops, [2]int{priv.blue_values[2], priv.blue_values[3]})
		if len(priv.blue_values) >= 6 do append(&tops, [2]int{priv.blue_values[4], priv.blue_values[5]})

		filt := make([dynamic]Pair, 0, len(stems), context.temp_allocator)
		for st in stems {
			if near_zone(st.lo, bottoms[:], priv.blue_fuzz) || near_zone(st.hi, tops[:], priv.blue_fuzz) {
				append(&filt, st)
			}
		}
		stems = filt
		for e in edges {
			y := int(math.round(e.pos * UNIT))
			if math.abs(e.a - e.b) < 1 do continue
			covered := false
			for st in stems {
				if min(st.lo, st.hi) - 1 <= y && y <= max(st.lo, st.hi) + 1 { covered = true; break }
			}
			if covered do continue
			if e.b > e.a && near_zone(y, bottoms[:], priv.blue_fuzz) {
				append(&stems, Pair{y + 21, y})
			} else if e.b < e.a && near_zone(y, tops[:], priv.blue_fuzz) {
				append(&stems, Pair{y, y - 20})
			}
		}
	}
	slice.sort_by(stems[:], proc(a, b: Pair) -> bool {
		if a.lo != b.lo do return a.lo < b.lo
		return a.hi < b.hi
	})
	args := make([dynamic]int, 0, len(stems) * 2, allocator)
	prev := 0
	for st in stems {
		append(&args, st.lo - prev, st.hi - st.lo)
		prev = st.hi
	}
	return args
}

snap64 :: proc(v: f64) -> f64 {
	return math.round(v * UNIT * 64.0) / 64.0
}

encode_charstring :: proc(cs: []Contour, width: int, priv: PrivateDict, horiz_hints: bool, allocator := context.temp_allocator) -> ([dynamic]u8, [4]f64, bool) {
	b := make([dynamic]u8, 0, 128, allocator)
	t2_num(&b, f64(width))

	if horiz_hints {
		hargs := stem_hints(cs, 1, priv, context.temp_allocator)
		if len(hargs) > 0 {
			// T2 stack max is 48 operands
			limit := min(len(hargs), 46)
			if limit % 2 != 0 do limit -= 1
			for a in hargs[:limit] do t2_num(&b, f64(a))
			put_u8(&b, 1) // hstem
		}
	}
	vargs := stem_hints(cs, 0, priv, context.temp_allocator)
	if len(vargs) > 0 {
		limit := min(len(vargs), 46)
		if limit % 2 != 0 do limit -= 1
		for a in vargs[:limit] do t2_num(&b, f64(a))
		put_u8(&b, 3) // vstem
	}

	cx, cy := 0.0, 0.0
	has_ink := false
	minx, miny: f64 = 1e30, 1e30
	maxx, maxy: f64 = -1e30, -1e30
	upd :: proc(x, y: f64, has_ink: ^bool, minx, miny, maxx, maxy: ^f64) {
		if !has_ink^ || x < minx^ do minx^ = x
		if !has_ink^ || y < miny^ do miny^ = y
		if !has_ink^ || x > maxx^ do maxx^ = x
		if !has_ink^ || y > maxy^ do maxy^ = y
		has_ink^ = true
	}

	for c in cs {
		if len(c) == 0 do continue
		x0, y0 := snap64(c[0].pts[0][0]), snap64(c[0].pts[0][1])
		dx, dy := x0 - cx, y0 - cy
		t2_num(&b, dx); t2_num(&b, dy); put_u8(&b, 21) // rmoveto
		cx, cy = x0, y0
		upd(cx, cy, &has_ink, &minx, &miny, &maxx, &maxy)

		for s in c {
			if s.n == 2 {
				ex, ey := snap64(s.pts[1][0]), snap64(s.pts[1][1])
				if ex != cx || ey != cy {
					t2_num(&b, ex - cx); t2_num(&b, ey - cy); put_u8(&b, 5) // rlineto
					cx, cy = ex, ey
					upd(cx, cy, &has_ink, &minx, &miny, &maxx, &maxy)
				}
			} else {
				p1, p2, p3: Pt
				if s.n == 3 {
					a, q, ep := s.pts[0], s.pts[1], s.pts[2]
					p1 = {a[0] + (q[0] - a[0]) * 2.0 / 3.0, a[1] + (q[1] - a[1]) * 2.0 / 3.0}
					p2 = {ep[0] + (q[0] - ep[0]) * 2.0 / 3.0, ep[1] + (q[1] - ep[1]) * 2.0 / 3.0}
					p3 = ep
				} else {
					p1, p2, p3 = s.pts[1], s.pts[2], s.pts[3]
				}
				x1, y1 := snap64(p1[0]), snap64(p1[1])
				x2, y2 := snap64(p2[0]), snap64(p2[1])
				x3, y3 := snap64(p3[0]), snap64(p3[1])
				t2_num(&b, x1 - cx); t2_num(&b, y1 - cy)
				t2_num(&b, x2 - x1); t2_num(&b, y2 - y1)
				t2_num(&b, x3 - x2); t2_num(&b, y3 - y2)
				put_u8(&b, 8) // rrcurveto
				upd(x1, y1, &has_ink, &minx, &miny, &maxx, &maxy)
				upd(x2, y2, &has_ink, &minx, &miny, &maxx, &maxy)
				upd(x3, y3, &has_ink, &minx, &miny, &maxx, &maxy)
				cx, cy = x3, y3
			}
		}
	}
	put_u8(&b, 14) // endchar
	if !has_ink do return b, {0, 0, 0, 0}, false
	return b, {minx, miny, maxx, maxy}, true
}

sfnt_checksum :: proc(data: []u8) -> u32 {
	sum: u32 = 0
	n := len(data)
	i := 0
	for i + 4 <= n {
		w, _ := endian.get_u32(data[i : i + 4], .Big)
		sum += w
		i += 4
	}
	if i < n {
		rem: [4]u8
		copy(rem[:], data[i:])
		w, _ := endian.get_u32(rem[:], .Big)
		sum += w
	}
	return sum
}

build_otf :: proc(d: ^FontDesign, allocator := context.allocator) -> []u8 {
	nglyphs := len(d.order)
	gid_of := make(map[string]int, nglyphs, context.temp_allocator)
	for nm, i in d.order do gid_of[nm] = i

	// 1. Encode all Type 2 CharStrings + collect bounds
	cstrs := make([][]u8, nglyphs, context.temp_allocator)
	bounds := make([][4]f64, nglyphs, context.temp_allocator)
	gminx, gminy, gmaxx, gmaxy := 0, 0, 0, 0
	any_ink := false
	max_adv := 0
	min_lsb := 1 << 30
	min_rsb := 1 << 30
	max_xext := -(1 << 30)

	for nm, i in d.order {
		w := d.widths[nm]
		if w > max_adv do max_adv = w
		cs_b, bb, has_ink := encode_charstring(d.glyphs[nm][:], w, d.private, d.horizontal_hints, context.temp_allocator)
		cstrs[i] = cs_b[:]
		bounds[i] = bb
		if has_ink {
			lx, ly := int(math.floor(bb[0])), int(math.floor(bb[1]))
			rx, ry := int(math.ceil(bb[2])), int(math.ceil(bb[3]))
			if !any_ink || lx < gminx do gminx = lx
			if !any_ink || ly < gminy do gminy = ly
			if !any_ink || rx > gmaxx do gmaxx = rx
			if !any_ink || ry > gmaxy do gmaxy = ry
			lsb := int(math.round(bb[0]))
			rsb := w - int(math.round(bb[2]))
			xext := int(math.round(bb[2]))
			if lsb < min_lsb do min_lsb = lsb
			if rsb < min_rsb do min_rsb = rsb
			if xext > max_xext do max_xext = xext
			any_ink = true
		}
	}
	if !any_ink { min_lsb = 0; min_rsb = 0; max_xext = 0 }

	// 2. Build CFF table
	ps_name := strings.concatenate({strings.join(strings.split(d.family, " ", context.temp_allocator), "", context.temp_allocator), "-Regular"}, context.temp_allocator)
	full_name := fmt.tprintf("%s Regular", d.family)

	// Custom strings (SIDs start at 391)
	cstrings := make([dynamic][]u8, 0, nglyphs + 8, context.temp_allocator)
	add_sid :: proc(list: ^[dynamic][]u8, s: string) -> int {
		sid := 391 + len(list)
		append(list, transmute([]u8)s)
		return sid
	}
	sid_ver := add_sid(&cstrings, "1.001")
	sid_full := add_sid(&cstrings, full_name)
	sid_fam := add_sid(&cstrings, d.family)
	sid_weight := add_sid(&cstrings, "Regular")
	glyph_sids := make([]u16, nglyphs, context.temp_allocator)
	glyph_sids[0] = 0 // .notdef
	for i in 1 ..< nglyphs {
		glyph_sids[i] = u16(add_sid(&cstrings, d.order[i]))
	}

	name_idx := cff_index({transmute([]u8)ps_name}, context.temp_allocator)
	str_idx := cff_index(cstrings[:], context.temp_allocator)
	gsubr_idx := cff_index({}, context.temp_allocator)
	cstr_idx := cff_index(cstrs, context.temp_allocator)

	// Charset format 0 (16-bit SID for every glyph except .notdef)
	charset := make([dynamic]u8, 0, 1 + 2 * nglyphs, context.temp_allocator)
	put_u8(&charset, 0)
	for i in 1 ..< nglyphs do put_u16be(&charset, glyph_sids[i])

	// Private DICT
	priv_dict := make([dynamic]u8, 0, 64, context.temp_allocator)
	if len(d.private.blue_values) > 0 {
		cff_dict_delta(&priv_dict, d.private.blue_values)
		put_u8(&priv_dict, 6)
	}
	if len(d.private.other_blues) > 0 {
		cff_dict_delta(&priv_dict, d.private.other_blues)
		put_u8(&priv_dict, 7)
	}
	cff_dict_real(&priv_dict, d.private.blue_scale); put_u8(&priv_dict, 12); put_u8(&priv_dict, 9)
	cff_dict_int(&priv_dict, d.private.blue_shift); put_u8(&priv_dict, 12); put_u8(&priv_dict, 10)
	cff_dict_int(&priv_dict, d.private.blue_fuzz); put_u8(&priv_dict, 12); put_u8(&priv_dict, 11)
	cff_dict_int(&priv_dict, d.private.std_hw); put_u8(&priv_dict, 10)
	cff_dict_int(&priv_dict, d.private.std_vw); put_u8(&priv_dict, 11)
	cff_dict_int(&priv_dict, 0); put_u8(&priv_dict, 20) // defaultWidthX = 0
	cff_dict_int(&priv_dict, 0); put_u8(&priv_dict, 21) // nominalWidthX = 0

	// Top DICT (two-pass to resolve exact offsets)
	build_top_dict :: proc(sid_ver, sid_full, sid_fam, sid_weight: int, bbox: [4]int,
		charset_off, cstr_off, priv_sz, priv_off: int) -> [dynamic]u8 {
		td := make([dynamic]u8, 0, 128, context.temp_allocator)
		cff_dict_int(&td, sid_ver); put_u8(&td, 0)
		cff_dict_int(&td, sid_full); put_u8(&td, 2)
		cff_dict_int(&td, sid_fam); put_u8(&td, 3)
		cff_dict_int(&td, sid_weight); put_u8(&td, 4)
		cff_dict_int(&td, bbox[0]); cff_dict_int(&td, bbox[1]); cff_dict_int(&td, bbox[2]); cff_dict_int(&td, bbox[3]); put_u8(&td, 5)
		cff_dict_int32(&td, charset_off); put_u8(&td, 15)
		cff_dict_int32(&td, cstr_off); put_u8(&td, 17)
		cff_dict_int32(&td, priv_sz); cff_dict_int32(&td, priv_off); put_u8(&td, 18)
		return td
	}

	bbox := [4]int{gminx, gminy, gmaxx, gmaxy}
	td_dummy := build_top_dict(sid_ver, sid_full, sid_fam, sid_weight, bbox, 0, 0, len(priv_dict), 0)
	td_idx_dummy := cff_index({td_dummy[:]}, context.temp_allocator)
	base_off := 4 + len(name_idx) + len(td_idx_dummy) + len(str_idx) + len(gsubr_idx)
	charset_off := base_off
	cstr_off := charset_off + len(charset)
	priv_off := cstr_off + len(cstr_idx)
	td_real := build_top_dict(sid_ver, sid_full, sid_fam, sid_weight, bbox, charset_off, cstr_off, len(priv_dict), priv_off)
	td_idx := cff_index({td_real[:]}, context.temp_allocator)

	cff := make([dynamic]u8, 0, priv_off + len(priv_dict), context.temp_allocator)
	append(&cff, 1, 0, 4, 4) // CFF Header (major=1, minor=0, hdrSize=4, offSize=4)
	append(&cff, ..name_idx[:])
	append(&cff, ..td_idx[:])
	append(&cff, ..str_idx[:])
	append(&cff, ..gsubr_idx[:])
	append(&cff, ..charset[:])
	append(&cff, ..cstr_idx[:])
	append(&cff, ..priv_dict[:])

	// 3. Build SFNT tables
	asc := int(d.ascent * UNIT)
	desc := -int(d.descent * UNIT)

	// head (54 bytes)
	head := make([dynamic]u8, 0, 54, context.temp_allocator)
	put_u32be(&head, 0x00010000) // version 1.0
	put_u32be(&head, u32(math.round(1.001 * 65536.0))) // fontRevision
	put_u32be(&head, 0)          // checkSumAdjustment (patched at end)
	put_u32be(&head, 0x5F0F3CF5) // magicNumber
	put_u16be(&head, 0x000B)     // flags
	put_u16be(&head, UPM)
	put_u64be(&head, 3849984000) // created
	put_u64be(&head, 3849984000) // modified
	put_i16be(&head, i16(gminx))
	put_i16be(&head, i16(gminy))
	put_i16be(&head, i16(gmaxx))
	put_i16be(&head, i16(gmaxy))
	put_u16be(&head, 0)          // macStyle
	put_u16be(&head, 8)          // lowestRecPPEM
	put_i16be(&head, 2)          // fontDirectionHint
	put_i16be(&head, 0)          // indexToLocFormat
	put_i16be(&head, 0)          // glyphDataFormat

	// hhea (36 bytes)
	hhea := make([dynamic]u8, 0, 36, context.temp_allocator)
	put_u32be(&hhea, 0x00010000)
	put_i16be(&hhea, i16(asc))
	put_i16be(&hhea, i16(desc))
	put_i16be(&hhea, 0) // lineGap
	put_u16be(&hhea, u16(max_adv))
	put_i16be(&hhea, i16(min_lsb))
	put_i16be(&hhea, i16(min_rsb))
	put_i16be(&hhea, i16(max_xext))
	put_i16be(&hhea, 1); put_i16be(&hhea, 0); put_i16be(&hhea, 0) // caret
	put_i16be(&hhea, 0); put_i16be(&hhea, 0); put_i16be(&hhea, 0); put_i16be(&hhea, 0) // reserved
	put_i16be(&hhea, 0) // metricDataFormat
	put_u16be(&hhea, u16(nglyphs))

	// maxp (v0.5 = 6 bytes for CFF)
	maxp := make([dynamic]u8, 0, 6, context.temp_allocator)
	put_u32be(&maxp, 0x00005000)
	put_u16be(&maxp, u16(nglyphs))

	// hmtx (4 * nglyphs)
	hmtx := make([dynamic]u8, 0, 4 * nglyphs, context.temp_allocator)
	for nm, i in d.order {
		put_u16be(&hmtx, u16(d.widths[nm]))
		put_i16be(&hmtx, i16(math.round(bounds[i][0])))
	}

	// OS/2 (v4 = 96 bytes)
	os2 := make([dynamic]u8, 0, 96, context.temp_allocator)
	avg_w := 0
	if nglyphs > 0 {
		sum_w := 0
		for nm in d.order do sum_w += d.widths[nm]
		avg_w = sum_w / nglyphs
	}
	first_cp, last_cp := 0xffff, 0
	for r in d.cmap {
		v := int(r)
		if v < first_cp do first_cp = v
		if v > last_cp do last_cp = v
	}
	win_asc := max(asc, gmaxy)
	win_desc := max(-desc, -gminy)
	put_u16be(&os2, 4)           // version 4
	put_i16be(&os2, i16(avg_w))
	put_u16be(&os2, 400)         // usWeightClass
	put_u16be(&os2, 4)           // usWidthClass
	put_u16be(&os2, 0)           // fsType
	put_i16be(&os2, 650); put_i16be(&os2, 600); put_i16be(&os2, 0); put_i16be(&os2, 75)   // ySubscript
	put_i16be(&os2, 650); put_i16be(&os2, 600); put_i16be(&os2, 0); put_i16be(&os2, 350)  // ySuperscript
	put_i16be(&os2, 50); put_i16be(&os2, 300) // strikeout
	put_i16be(&os2, 0)           // sFamilyClass
	for _ in 0 ..< 10 do put_u8(&os2, 0) // panose
	put_u32be(&os2, 3); put_u32be(&os2, 0); put_u32be(&os2, 0); put_u32be(&os2, 0) // ulUnicodeRange
	append(&os2, 'H', '3', 'P', 'C') // achVendID
	put_u16be(&os2, 0x00C0)      // fsSelection (REGULAR | USE_TYPO_METRICS)
	put_u16be(&os2, u16(first_cp))
	put_u16be(&os2, u16(last_cp))
	put_i16be(&os2, i16(asc))
	put_i16be(&os2, i16(desc))
	put_i16be(&os2, 0)           // sTypoLineGap
	put_u16be(&os2, u16(win_asc))
	put_u16be(&os2, u16(win_desc))
	put_u32be(&os2, 1); put_u32be(&os2, 0) // ulCodePageRange
	put_i16be(&os2, i16(fu(d.x_height)))
	put_i16be(&os2, i16(fu(d.cap)))
	put_u16be(&os2, 0)           // usDefaultChar
	put_u16be(&os2, 32)          // usBreakChar
	put_u16be(&os2, 1)           // usMaxContext

	// post (v3.0 = 32 bytes for CFF)
	post := make([dynamic]u8, 0, 32, context.temp_allocator)
	put_u32be(&post, 0x00030000)
	put_u32be(&post, 0)          // italicAngle
	put_i16be(&post, -95)        // underlinePosition
	put_i16be(&post, 63)         // underlineThickness
	put_u32be(&post, 0)          // isFixedPitch
	put_u32be(&post, 0); put_u32be(&post, 0); put_u32be(&post, 0); put_u32be(&post, 0)

	// cmap (format 4 subtable for Platform 0/3 & Platform 3/1)
	MapEntry :: struct { cp: u16, gid: u16 }
	mentries := make([dynamic]MapEntry, 0, len(d.cmap), context.temp_allocator)
	for r, nm in d.cmap {
		if u32(r) <= 0xFFFF {
			append(&mentries, MapEntry{u16(r), u16(gid_of[nm])})
		}
	}
	slice.sort_by(mentries[:], proc(a, b: MapEntry) -> bool { return a.cp < b.cp })
	Seg4 :: struct { start, end: u16, delta: i16, use_arr: bool, arr_idx: int }
	segs := make([dynamic]Seg4, 0, len(mentries) + 1, context.temp_allocator)
	gid_arr := make([dynamic]u16, 0, len(mentries), context.temp_allocator)
	for i := 0; i < len(mentries); {
		j := i
		for j + 1 < len(mentries) && mentries[j + 1].cp == mentries[j].cp + 1 do j += 1
		// Check constant delta
		d0 := int(mentries[i].gid) - int(mentries[i].cp)
		const_d := true
		for k in i + 1 ..= j {
			if int(mentries[k].gid) - int(mentries[k].cp) != d0 { const_d = false; break }
		}
		if const_d {
			append(&segs, Seg4{mentries[i].cp, mentries[j].cp, i16(d0 & 0xFFFF), false, 0})
		} else {
			aidx := len(gid_arr)
			for k in i ..= j do append(&gid_arr, mentries[k].gid)
			append(&segs, Seg4{mentries[i].cp, mentries[j].cp, 0, true, aidx})
		}
		i = j + 1
	}
	append(&segs, Seg4{0xFFFF, 0xFFFF, 1, false, 0})
	nseg := len(segs)
	sub4 := make([dynamic]u8, 0, 16 + nseg * 8 + len(gid_arr) * 2, context.temp_allocator)
	seg_x2 := u16(nseg * 2)
	sr := u16(2)
	es := u16(0)
	for sr * 2 <= seg_x2 { sr *= 2; es += 1 }
	rs := seg_x2 - sr
	sub4_len := u16(14 + nseg * 8 + 2 + len(gid_arr) * 2)
	put_u16be(&sub4, 4) // format
	put_u16be(&sub4, sub4_len)
	put_u16be(&sub4, 0) // language
	put_u16be(&sub4, seg_x2)
	put_u16be(&sub4, sr)
	put_u16be(&sub4, es)
	put_u16be(&sub4, rs)
	for s in segs do put_u16be(&sub4, s.end)
	put_u16be(&sub4, 0) // reservedPad
	for s in segs do put_u16be(&sub4, s.start)
	for s in segs do put_i16be(&sub4, s.delta)
	for s, idx in segs {
		if !s.use_arr {
			put_u16be(&sub4, 0)
		} else {
			// Offset in bytes from this idRangeOffset word to gid_arr[s.arr_idx]
			rem_words := nseg - idx
			put_u16be(&sub4, u16((rem_words + s.arr_idx) * 2))
		}
	}
	for g in gid_arr do put_u16be(&sub4, g)

	cmap := make([dynamic]u8, 0, 4 + 16 + len(sub4), context.temp_allocator)
	put_u16be(&cmap, 0) // version
	put_u16be(&cmap, 2) // numTables
	sub_off := u32(4 + 16)
	put_u16be(&cmap, 0); put_u16be(&cmap, 3); put_u32be(&cmap, sub_off) // Unicode BMP
	put_u16be(&cmap, 3); put_u16be(&cmap, 1); put_u32be(&cmap, sub_off) // Windows BMP
	append(&cmap, ..sub4[:])

	// name table (IDs 1,2,3,4,5,6 for Mac 1/0 + Windows 3/1)
	NameRec :: struct { pid, eid, lid, nid: u16, data: []u8 }
	nrecs := make([dynamic]NameRec, 0, 12, context.temp_allocator)
	pairs := [6]struct{ id: u16, val: string }{
		{1, d.family},
		{2, "Regular"},
		{3, fmt.tprintf("%s-1.001", ps_name)},
		{4, full_name},
		{5, "Version 1.001"},
		{6, ps_name},
	}
	for p in pairs {
		append(&nrecs, NameRec{1, 0, 0, p.id, transmute([]u8)p.val})
	}
	for p in pairs {
		u16b := make([dynamic]u8, 0, len(p.val) * 2, context.temp_allocator)
		for r in p.val do put_u16be(&u16b, u16(r))
		append(&nrecs, NameRec{3, 1, 0x0409, p.id, u16b[:]})
	}
	name_tbl := make([dynamic]u8, 0, 256, context.temp_allocator)
	put_u16be(&name_tbl, 0) // format
	put_u16be(&name_tbl, u16(len(nrecs)))
	put_u16be(&name_tbl, u16(6 + len(nrecs) * 12))
	str_off: u16 = 0
	for r in nrecs {
		put_u16be(&name_tbl, r.pid)
		put_u16be(&name_tbl, r.eid)
		put_u16be(&name_tbl, r.lid)
		put_u16be(&name_tbl, r.nid)
		put_u16be(&name_tbl, u16(len(r.data)))
		put_u16be(&name_tbl, str_off)
		str_off += u16(len(r.data))
	}
	for r in nrecs do append(&name_tbl, ..r.data)

	// kern table (format 0) if non-empty
	KernOut :: struct { l, r: u16, v: i16 }
	klist := make([dynamic]KernOut, 0, len(d.kerning), context.temp_allocator)
	for kp, kv in d.kerning {
		if kv == 0 do continue
		lnm, lok := d.cmap[kp.left]
		rnm, rok := d.cmap[kp.right]
		if !lok || !rok do continue
		append(&klist, KernOut{u16(gid_of[lnm]), u16(gid_of[rnm]), i16(fu(f64(kv)))})
	}
	kern_tbl := make([dynamic]u8, 0, 16 + len(klist) * 6, context.temp_allocator)
	if len(klist) > 0 {
		slice.sort_by(klist[:], proc(a, b: KernOut) -> bool {
			if a.l != b.l do return a.l < b.l
			return a.r < b.r
		})
		np := u16(len(klist))
		ksr := u16(6)
		kes := u16(0)
		for ksr * 2 <= np * 6 { ksr *= 2; kes += 1 }
		krs := np * 6 - ksr
		put_u16be(&kern_tbl, 0) // version
		put_u16be(&kern_tbl, 1) // nTables
		put_u16be(&kern_tbl, 0) // subtable version
		put_u16be(&kern_tbl, u16(14 + len(klist) * 6))
		put_u16be(&kern_tbl, 1) // coverage (horizontal format 0)
		put_u16be(&kern_tbl, np)
		put_u16be(&kern_tbl, ksr)
		put_u16be(&kern_tbl, kes)
		put_u16be(&kern_tbl, krs)
		for k in klist {
			put_u16be(&kern_tbl, k.l)
			put_u16be(&kern_tbl, k.r)
			put_i16be(&kern_tbl, k.v)
		}
	}

	// Assemble SFNT ('OTTO') sorted by tag
	Table :: struct { tag: string, data: []u8 }
	tables := make([dynamic]Table, 0, 10, context.temp_allocator)
	append(&tables, Table{"CFF ", cff[:]})
	append(&tables, Table{"OS/2", os2[:]})
	append(&tables, Table{"cmap", cmap[:]})
	append(&tables, Table{"head", head[:]})
	append(&tables, Table{"hhea", hhea[:]})
	append(&tables, Table{"hmtx", hmtx[:]})
	if len(kern_tbl) > 0 do append(&tables, Table{"kern", kern_tbl[:]})
	append(&tables, Table{"maxp", maxp[:]})
	append(&tables, Table{"name", name_tbl[:]})
	append(&tables, Table{"post", post[:]})
	slice.sort_by(tables[:], proc(a, b: Table) -> bool { return a.tag < b.tag })

	nt := u16(len(tables))
	tsr := u16(16)
	tes := u16(0)
	for tsr * 2 <= nt * 16 { tsr *= 2; tes += 1 }
	trs := nt * 16 - tsr

	out := make([dynamic]u8, 0, 65536, allocator)
	append(&out, 'O', 'T', 'T', 'O')
	put_u16be(&out, nt)
	put_u16be(&out, tsr)
	put_u16be(&out, tes)
	put_u16be(&out, trs)

	cur_off := 12 + len(tables) * 16
	head_off := 0
	for t in tables {
		if t.tag == "head" do head_off = cur_off
		append(&out, t.tag[0], t.tag[1], t.tag[2], t.tag[3])
		put_u32be(&out, sfnt_checksum(t.data))
		put_u32be(&out, u32(cur_off))
		put_u32be(&out, u32(len(t.data)))
		cur_off += (len(t.data) + 3) & ~int(3)
	}
	for t in tables {
		append(&out, ..t.data)
		for len(out) % 4 != 0 do append(&out, 0)
	}
	adj := u32(0xB1B0AFBA) - sfnt_checksum(out[:])
	endian.put_u32(out[head_off + 8 : head_off + 12], .Big, adj)
	return out[:]
}
