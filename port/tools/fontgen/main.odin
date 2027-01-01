#+feature dynamic-literals
// port/tools/fontgen/main.odin:
// Generates deterministic Conduit and TV Nord OpenType font assets for the UI.
//
// Usage:
//   fontgen conduit [--repo DIR] [--package PATH] [--output PATH] [--verify-only] [--inspect] [--preview FILE.png]
//   fontgen tvnord  [--output PATH] [--verify-only]
package main

import libc "core:c"
import "core:encoding/endian"
import "core:fmt"
import "core:hash"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"

foreign import dl "system:dl"
@(default_calling_convention = "c")
foreign dl {
	dlopen :: proc(filename: cstring, flags: libc.int) -> rawptr ---
	dlsym  :: proc(handle: rawptr, symbol: cstring) -> rawptr ---
}

FT_Pos :: libc.long
FT_Error :: libc.int
FT_ULong :: libc.ulong
FT_UInt :: libc.uint
FT_Int32 :: i32

FT_Bitmap :: struct {
	rows:         libc.uint,
	width:        libc.uint,
	pitch:        libc.int,
	buffer:       [^]u8,
	num_grays:    u16,
	pixel_mode:   u8,
	palette_mode: u8,
	palette:      rawptr,
}

FT_Glyph_Metrics :: struct {
	width:        FT_Pos,
	height:       FT_Pos,
	horiBearingX: FT_Pos,
	horiBearingY: FT_Pos,
	horiAdvance:  FT_Pos,
	vertBearingX: FT_Pos,
	vertBearingY: FT_Pos,
	vertAdvance:  FT_Pos,
}

FT_Vector :: struct { x, y: FT_Pos }

FT_GlyphSlotRec :: struct {
	library:           rawptr,
	face:              rawptr,
	next:              rawptr,
	glyph_index:       FT_UInt,
	generic_data:      rawptr,
	generic_finalizer: rawptr,
	metrics:           FT_Glyph_Metrics,
	linearHoriAdvance: FT_Pos,
	linearVertAdvance: FT_Pos,
	advance:           FT_Vector,
	format:            libc.uint,
	bitmap:            FT_Bitmap,
	bitmap_left:       libc.int,
	bitmap_top:        libc.int,
}

// Minimal FT_FaceRec prefix (x86_64 LP64 FreeType 2 ABI)
FT_FaceRec :: struct {
	num_faces:           libc.long,
	face_index:          libc.long,
	face_flags:          libc.long,
	style_flags:         libc.long,
	num_glyphs:          libc.long,
	family_name:         cstring,
	style_name:          cstring,
	num_fixed_sizes:     libc.int,
	available_sizes:     rawptr,
	num_charmaps:        libc.int,
	charmaps:            rawptr,
	generic_data:        rawptr,
	generic_finalizer:   rawptr,
	bbox_xmin:           FT_Pos,
	bbox_ymin:           FT_Pos,
	bbox_xmax:           FT_Pos,
	bbox_ymax:           FT_Pos,
	units_per_EM:        u16,
	ascender:            i16,
	descender:           i16,
	height:              i16,
	max_advance_width:   i16,
	max_advance_height:  i16,
	underline_position:  i16,
	underline_thickness: i16,
	glyph:               ^FT_GlyphSlotRec,
}

FtApi :: struct {
	init:           proc "c" (alib: ^rawptr) -> FT_Error,
	done:           proc "c" (lib: rawptr) -> FT_Error,
	new_mem_face:   proc "c" (lib: rawptr, buf: [^]u8, sz: libc.long, idx: libc.long, aface: ^^FT_FaceRec) -> FT_Error,
	done_face:      proc "c" (face: ^FT_FaceRec) -> FT_Error,
	set_pixel_size: proc "c" (face: ^FT_FaceRec, w, h: FT_UInt) -> FT_Error,
	get_char_index: proc "c" (face: ^FT_FaceRec, charcode: FT_ULong) -> FT_UInt,
	load_glyph:     proc "c" (face: ^FT_FaceRec, gid: FT_UInt, flags: FT_Int32) -> FT_Error,
	render_glyph:   proc "c" (slot: ^FT_GlyphSlotRec, mode: libc.uint) -> FT_Error,
}

load_ft :: proc() -> (FtApi, bool) {
	h: rawptr
	for lib in ([3]cstring{"libfreetype.so.6", "libfreetype.so", "/usr/lib/x86_64-linux-gnu/libfreetype.so.6"}) {
		h = dlopen(lib, 1)
		if h != nil do break
	}
	if h == nil do return {}, false
	api := FtApi{
		init = auto_cast dlsym(h, "FT_Init_FreeType"),
		done = auto_cast dlsym(h, "FT_Done_FreeType"),
		new_mem_face = auto_cast dlsym(h, "FT_New_Memory_Face"),
		done_face = auto_cast dlsym(h, "FT_Done_Face"),
		set_pixel_size = auto_cast dlsym(h, "FT_Set_Pixel_Sizes"),
		get_char_index = auto_cast dlsym(h, "FT_Get_Char_Index"),
		load_glyph = auto_cast dlsym(h, "FT_Load_Glyph"),
		render_glyph = auto_cast dlsym(h, "FT_Render_Glyph"),
	}
	ok := api.init != nil && api.new_mem_face != nil && api.set_pixel_size != nil &&
		api.get_char_index != nil && api.load_glyph != nil && api.render_glyph != nil
	return api, ok
}

pjoin :: proc(elems: []string, allocator := context.temp_allocator) -> string {
	s, _ := filepath.join(elems, allocator)
	return s
}

find_repo_root :: proc() -> string {
	cur, err := os.get_working_directory(context.temp_allocator)
	if err == nil {
		for {
			if os.exists(pjoin({cur, "port", "data", "fonts"})) do return cur
			parent := filepath.dir(cur)
			if parent == cur || len(parent) == 0 do break
			cur = parent
		}
	}
	return "."
}

add_extensions_to_design :: proc(d: ^FontDesign, cap, xheight: f64, retail: ^Strike) {
	existing := make(map[rune][dynamic]Contour, len(d.cmap), context.temp_allocator)
	for r, nm in d.cmap do existing[r] = d.glyphs[nm]
	shapes := extended_shapes(existing, cap, xheight)
	ext := all_extended_chars(context.temp_allocator)
	for r in ext {
		ops := shapes[r][:]
		w: int
		if retail != nil {
			if g, ok := retail.glyphs[r]; ok {
				min_r, max_r := g.height, -1
				min_c, max_c := g.width, -1
				for ry in 0 ..< g.height {
					for cx in 0 ..< g.width {
						if g.alpha[ry * g.width + cx] >= 128 {
							if ry < min_r do min_r = ry
							if ry > max_r do max_r = ry
							if cx < min_c do min_c = cx
							if cx > max_c do max_c = cx
						}
					}
				}
				if max_r >= min_r && max_c >= min_c {
					ops = place_ops(ops, f64(g.bearing + min_c), f64(g.top - max_r - 1),
						f64(g.bearing + max_c + 1), f64(g.top - min_r), context.temp_allocator)[:]
				}
				w = fu(f64(g.advance))
			} else {
				sc := f64(MASTER) / 18.0
				ops = scale_move(ops, sc, sc, 0, -sc, context.temp_allocator)[:]
				w = fu(25.0 * sc)
			}
		} else {
			ops = scale_move(ops, cap / 26.0, cap / 26.0, 0, 0, context.temp_allocator)[:]
			l, _, rr, _ := ink_box(ops)
			gap := 1.25 if strings.contains_rune("‘’‚“”„‹›", r) else 1.5
			ops = scale_move(ops, 1, 1, gap - l, 0, context.temp_allocator)[:]
			w = fu(rr - l + 2 * gap)
		}
		nm := glyph_name(r, context.allocator)
		d.cmap[r] = nm
		append(&d.order, nm)
		d.glyphs[nm] = orient_contours(contours_from_ops(ops, context.temp_allocator)[:], true)
		d.widths[nm] = w
	}
}

build_conduit_otf :: proc(retail: ^Strike) -> []u8 {
	shapes := conduit_masters(true)
	add_symbols(&shapes)
	chars := all_base_chars(context.temp_allocator)

	d := FontDesign{
		order = make([dynamic]string, 0, 260),
		glyphs = make(map[string][dynamic]Contour, 260),
		widths = make(map[string]int, 260),
		cmap = make(map[rune]string, 260),
		kerning = retail.kerning,
		ascent = retail.ascent,
		descent = retail.descent,
		family = "Halo 3 Conduit",
		cap = CAP * INK_SCALE_Y,
		x_height = X_HEIGHT * INK_SCALE_Y,
		horizontal_hints = false,
	}
	append(&d.order, ".notdef")
	d.widths[".notdef"] = 500
	notdef_ops := ops_concat(box_ops(1, 0, 14, 23, context.temp_allocator)[:], box_ops(3, 2, 12, 21, context.temp_allocator)[:], allocator = context.temp_allocator)
	d.glyphs[".notdef"] = orient_contours(contours_from_ops(notdef_ops[:], context.temp_allocator)[:], true)

	for r in chars {
		nm := glyph_name(r, context.allocator)
		d.cmap[r] = nm
		append(&d.order, nm)
		adv := retail.glyphs[r].advance if r in retail.glyphs else 12
		d.widths[nm] = fu(f64(adv))
	}

	d.glyphs[d.cmap[' ']] = make([dynamic]Contour, 0)
	d.glyphs[d.cmap[0x00A0]] = make([dynamic]Contour, 0)

	for r, ops in shapes {
		nm, ok := d.cmap[r]
		if !ok do continue
		cs: [dynamic]Contour
		if b, has_b := bearing_for(r); has_b {
			cs = orient_contours(contours_from_ops(scale_move(ops[:], x = b, allocator = context.temp_allocator)[:], context.temp_allocator)[:], true)
			for i in 0 ..< len(cs) {
				cs[i] = ease_vertices(cs[i])
			}
			if r == 'i' || r == 'j' {
				append(&cs, circle_contour(stem_center(cs[0]), CAP - 1.625, 2))
			}
		} else if r == '¨' {
			cs = contours_from_ops(ops[:])
		} else if sb, has_sb := symbol_box_for(r); has_sb {
			cs = orient_contours(contours_from_ops(place_ops(ops[:], sb[0], sb[1], sb[2], sb[3], context.temp_allocator)[:], context.temp_allocator)[:], true)
		} else {
			cs = orient_contours(contours_from_ops(ops[:], context.temp_allocator)[:], true)
		}
		d.glyphs[nm] = cs
	}

	// Accented Latin-1 letters
	for r in chars {
		nm := d.cmap[r]
		if nm in d.glyphs do continue
		base, mark, ok := nfd_decompose(r)
		if !ok {
			d.glyphs[nm] = make([dynamic]Contour, 0)
			continue
		}
		bcs := d.glyphs[d.cmap[base]][:]
		if base == 'i' && len(bcs) > 1 do bcs = bcs[:1]
		bops := ops_from_contours(bcs, context.temp_allocator)
		l, _, rr, _ := ink_box(bops[:])
		cx := (l + rr) * 0.5
		acc: [dynamic]Op
		if mark == 0x0327 {
			acc = place_ops(shapes['¸'][:], cx - 2.875, -9.5, cx + 2.875, 0.9, context.temp_allocator)
		} else {
			acc = accent_ops(mark, cx, is_ascii_upper(base))
		}
		if mark == 0x0327 || (base == 'A' && mark == 0x030A) {
			d.glyphs[nm] = orient_contours(contours_from_ops(union_ops(bops[:], acc[:], context.temp_allocator)[:], context.temp_allocator)[:], true)
		} else {
			acs := orient_contours(contours_from_ops(acc[:], context.temp_allocator)[:], true)
			comb := make([dynamic]Contour, 0, len(bcs) + len(acs))
			append(&comb, ..bcs)
			append(&comb, ..acs[:])
			d.glyphs[nm] = comb
		}
	}

	// Apply Conduit INK_SCALE_X, INK_SCALE_Y and keep dots circular
	sx, sy := INK_SCALE_X, INK_SCALE_Y
	for r in chars {
		nm := d.cmap[r]
		cs := d.glyphs[nm]
		shift := 0.0
		switch r {
		case ')', '}': shift = 1.25
		case ']': shift = 1.5
		case 'J': shift = 0.75
		}
		res := contours_from_ops(scale_move(ops_from_contours(cs[:], context.temp_allocator)[:], sx, sy, shift, 0, context.temp_allocator)[:])
		if r == 'i' || r == 'j' || r == 'ï' || r == 'Ï' {
			for i in 1 ..< len(cs) {
				if len(cs[i]) == 0 do continue
				cx_sum, cy_sum := 0.0, 0.0
				for s in cs[i] { cx_sum += s.pts[0][0]; cy_sum += s.pts[0][1] }
				cx_m := cx_sum / f64(len(cs[i]))
				cy_m := cy_sum / f64(len(cs[i]))
				rad := math.abs(cs[i][0].pts[0][0] - cx_m)
				res[i] = circle_contour(cx_m * sx, cy_m * sy, rad * (sx + sy) * 0.5)
			}
		}
		d.glyphs[nm] = res
	}

	bv := [6]int{fu(-ROUND_OVERSHOOT * sy), 0, fu(X_HEIGHT * sy), fu((X_HEIGHT + ROUND_OVERSHOOT) * sy), fu(CAP * sy), fu((CAP + ROUND_OVERSHOOT) * sy)}
	ob := [2]int{fu((DESCENDER - OVERSHOOT) * sy), fu(DESCENDER * sy)}
	d.private = PrivateDict{
		blue_values = bv[:],
		other_blues = ob[:],
		std_hw = fu(BAR * sy),
		std_vw = fu(STEM * sx),
		blue_scale = 0.039625,
		blue_shift = 7,
		blue_fuzz = 1,
	}
	add_extensions_to_design(&d, CAP * sy, X_HEIGHT * sy, retail)
	return build_otf(&d)
}

build_tvnord_otf :: proc() -> []u8 {
	shapes := tvnord_body_masters()
	chars := all_base_chars(context.temp_allocator)
	bv := [6]int{fu(-TV_OVER), 0, fu(TV_XHEIGHT), fu(TV_XHEIGHT + TV_OVER), fu(TV_HEIGHT), fu(TV_HEIGHT + TV_OVER)}
	ob := [2]int{fu(TV_DEPTH - TV_OVER), fu(TV_DEPTH)}

	d := FontDesign{
		order = make([dynamic]string, 0, 260),
		glyphs = make(map[string][dynamic]Contour, 260),
		widths = make(map[string]int, 260),
		cmap = make(map[rune]string, 260),
		ascent = 24.75,
		descent = 7.25,
		family = "Halo 3 TV Nord",
		private = PrivateDict{
			blue_values = bv[:],
			other_blues = ob[:],
			std_hw = fu(TV_HBAR),
			std_vw = fu(TV_VSTEM),
			blue_scale = 0.039625,
			blue_shift = 7,
			blue_fuzz = 1,
		},
		cap = TV_HEIGHT,
		x_height = TV_XHEIGHT,
		horizontal_hints = true,
	}
	append(&d.order, ".notdef")
	d.widths[".notdef"] = 480
	nd := ops_concat(box_ops(1, 0, 12, 18, context.temp_allocator)[:], box_ops(3, 2, 10, 16, context.temp_allocator)[:], allocator = context.temp_allocator)
	d.glyphs[".notdef"] = orient_contours(contours_from_ops(nd[:], context.temp_allocator)[:], true)

	fixed_cell :: proc(r: rune) -> (f64, bool) {
		switch r {
		case '.', ',', ':', ';': return 6.1, true
		case '!': return 8.1, true
		case '\'': return 6.8, true
		case '"': return 11.1, true
		case '(', ')', '[', ']', '{', '}', '/', '\\': return 8.8, true
		case '+', '<', '=', '>', '^', '~', '|', '`', '_': return 16, true
		case '-': return 6.65, true
		case '%': return 23, true
		case '@': return 32, true
		case '0' ..= '9': return 14.25, true
		}
		return 0, false
	}

	for r in chars {
		nm := glyph_name(r, context.allocator)
		d.cmap[r] = nm
		append(&d.order, nm)
		if r == ' ' || r == 0x00A0 {
			d.glyphs[nm] = make([dynamic]Contour, 0)
			d.widths[nm] = fu(6.65)
			continue
		}
		ops: []Op
		if o, ok := shapes[r]; ok {
			ops = o[:]
		} else if base, mark, ok2 := nfd_decompose(r); ok2 {
			bo := box_ops(0, 0, TV_VSTEM, TV_XHEIGHT, context.temp_allocator)[:] if base == 'i' else shapes[base][:]
			l, _, rr, _ := ink_box(bo)
			cx := (l + rr) * 0.5
			if mark == 0x0327 {
				acc := place_ops(shapes['¸'][:], cx - 2, -6.38, cx + 2, 0.6, context.temp_allocator)
				ops = union_ops(bo, acc[:], context.temp_allocator)[:]
			} else {
				acc := accent_ops(mark, 0, is_ascii_upper(base))
				low := 28.625 if is_ascii_upper(base) else 20.875
				zone := TV_HEIGHT if is_ascii_upper(base) else TV_XHEIGHT
				ops = ops_concat(bo, scale_move(acc[:], 0.77, 0.79, cx, zone + 1.25 - low * 0.79, context.temp_allocator)[:], allocator = context.temp_allocator)[:]
			}
		} else {
			d.glyphs[nm] = make([dynamic]Contour, 0)
			d.widths[nm] = fu(6.65)
			continue
		}
		l, _, rr, _ := ink_box(ops)
		gap := 1.35
		if strings.contains_rune("HIEFLMNBPhiklmnpru", r) {
			gap = 1.55
		} else if strings.contains_rune("ATVWXYvwyjx.,:;", r) {
			gap = 0.78
		}
		width := rr - l + 2 * gap
		if fc, has_fc := fixed_cell(r); has_fc {
			width = fc
			gap = (width - rr + l) * 0.5
		} else if r == 'j' {
			width, gap = 5.2, -1.0
		}
		d.glyphs[nm] = orient_contours(contours_from_ops(scale_move(ops, 1, 1, gap - l, 0, context.temp_allocator)[:], context.temp_allocator)[:], true)
		d.widths[nm] = fu(width)
	}
	add_extensions_to_design(&d, TV_HEIGHT, TV_XHEIGHT, nil)
	return build_otf(&d)
}

// Pure-Odin minimal RGB PNG writer for --preview
write_png_rgb :: proc(path: string, w, h: int, rgb: []u8) -> bool {
	out := make([dynamic]u8, 0, w * h * 3 + 1024, context.temp_allocator)
	append(&out, 137, 80, 78, 71, 13, 10, 26, 10)
	emit_chunk :: proc(out: ^[dynamic]u8, tag: string, payload: []u8) {
		put_u32be(out, u32(len(payload)))
		start := len(out)
		append(out, tag[0], tag[1], tag[2], tag[3])
		append(out, ..payload)
		put_u32be(out, hash.crc32(out[start:]))
	}
	ihdr := make([dynamic]u8, 0, 13, context.temp_allocator)
	put_u32be(&ihdr, u32(w)); put_u32be(&ihdr, u32(h))
	append(&ihdr, 8, 2, 0, 0, 0)
	emit_chunk(&out, "IHDR", ihdr[:])

	raw := make([dynamic]u8, 0, h * (1 + w * 3), context.temp_allocator)
	for y in 0 ..< h {
		append(&raw, 0)
		append(&raw, ..rgb[y * w * 3 : (y + 1) * w * 3])
	}
	zlib_b := make([dynamic]u8, 0, len(raw) + 64, context.temp_allocator)
	append(&zlib_b, 0x78, 0x01)
	s1: u32 = 1; s2: u32 = 0
	for b in raw { s1 = (s1 + u32(b)) % 65521; s2 = (s2 + s1) % 65521 }
	off := 0
	for off < len(raw) {
		n := min(65535, len(raw) - off)
		last: u8 = 1 if (off + n >= len(raw)) else 0
		append(&zlib_b, last)
		append(&zlib_b, u8(n & 0xff), u8(n >> 8), u8((~n) & 0xff), u8(((~n) >> 8) & 0xff))
		append(&zlib_b, ..raw[off : off + n])
		off += n
	}
	put_u32be(&zlib_b, (s2 << 16) | s1)
	emit_chunk(&out, "IDAT", zlib_b[:])
	emit_chunk(&out, "IEND", {})
	return os.write_entire_file(path, out[:]) == nil
}

// Verify SFNT structure, checksums, cmap coverage, FreeType rasterization, and optional retail IoU + proportions.
verify_otf :: proc(data: []u8, expected_family: string, retail: ^Strike, sizes: []int, inspect: bool, check_props: bool) -> bool {
	if len(data) < 12 || string(data[0:4]) != "OTTO" {
		fmt.eprintln("verify: not an OTTO CFF OpenType font")
		return false
	}
	if sfnt_checksum(data) != 0xB1B0AFBA {
		fmt.eprintfln("verify: bad SFNT whole-file checksum 0x%08x (expected 0xB1B0AFBA)", sfnt_checksum(data))
		return false
	}
	nt, _ := endian.get_u16(data[4:6], .Big)
	if len(data) < 12 + int(nt) * 16 {
		fmt.eprintln("verify: truncated table directory")
		return false
	}
	head_off := -1
	for i in 0 ..< int(nt) {
		eb := 12 + i * 16
		tag := string(data[eb : eb + 4])
		cs, _ := endian.get_u32(data[eb + 4 : eb + 8], .Big)
		off, _ := endian.get_u32(data[eb + 8 : eb + 12], .Big)
		tlen, _ := endian.get_u32(data[eb + 12 : eb + 16], .Big)
		if int(off + tlen) > len(data) {
			fmt.eprintfln("verify: table %s out of range", tag)
			return false
		}
		if tag == "head" {
			head_off = int(off)
		} else if sfnt_checksum(data[off : off + tlen]) != cs {
			fmt.eprintfln("verify: bad checksum for table %s", tag)
			return false
		}
	}
	if head_off < 0 { fmt.eprintln("verify: missing head table"); return false }
	upm, _ := endian.get_u16(data[head_off + 18 : head_off + 20], .Big)
	if upm != UPM {
		fmt.eprintfln("verify: unitsPerEm=%d (expected %d)", upm, UPM)
		return false
	}

	ft, ok_ft := load_ft()
	if !ok_ft {
		fmt.eprintln("verify: libfreetype.so.6 not available")
		return false
	}
	lib: rawptr
	if ft.init(&lib) != 0 { fmt.eprintln("verify: FT_Init_FreeType failed"); return false }
	defer _ = ft.done(lib)
	face: ^FT_FaceRec
	if ft.new_mem_face(lib, raw_data(data), libc.long(len(data)), 0, &face) != 0 {
		fmt.eprintln("verify: FT_New_Memory_Face failed")
		return false
	}
	defer _ = ft.done_face(face)
	fam := string(face.family_name) if face.family_name != nil else ""
	if fam != expected_family {
		fmt.eprintfln("verify: family '%s' != '%s'", fam, expected_family)
		return false
	}

	chars := all_chars(context.temp_allocator)
	for r in chars {
		if ft.get_char_index(face, FT_ULong(r)) == 0 {
			fmt.eprintfln("verify: missing cmap entry for U+%04X", u32(r))
			return false
		}
	}

	// Rasterize every glyph at every requested pixel size
	for sz in sizes {
		if ft.set_pixel_size(face, 0, FT_UInt(sz)) != 0 { return false }
		for r in chars {
			gid := ft.get_char_index(face, FT_ULong(r))
			if ft.load_glyph(face, gid, 0) != 0 { return false }
			if ft.render_glyph(face.glyph, 0) != 0 { return false }
			has_ink := face.glyph.bitmap.width > 0 && face.glyph.bitmap.rows > 0
			want_ink := (r != ' ' && r != 0x00A0)
			if has_ink != want_ink {
				fmt.eprintfln("verify: ink mismatch for U+%04X at %d px (got %v, want %v)", u32(r), sz, has_ink, want_ink)
				return false
			}
		}
	}

	// Retail 32 px alphanumeric IoU comparison
	if retail != nil {
		_ = ft.set_pixel_size(face, 0, MASTER)
		sum_iou := 0.0
		cnt := 0
		for r in chars {
			if !is_ascii_alnum(r) do continue
			rb, ok := retail.glyphs[r]
			if !ok do continue
			gid := ft.get_char_index(face, FT_ULong(r))
			if ft.load_glyph(face, gid, 0) != 0 || ft.render_glyph(face.glyph, 0) != 0 do continue
			bm := face.glyph.bitmap
			bx := int(face.glyph.bitmap_left)
			by := -int(face.glyph.bitmap_top)
			bw, bh := int(bm.width), int(bm.rows)
			pitch := int(bm.pitch)
			lx := min(rb.bearing, bx) - 2
			ly := min(-rb.top, by) - 2
			w := max(rb.bearing + rb.width, bx + bw) - lx + 2
			h := max(-rb.top + rb.height, by + bh) - ly + 2
			inter, uni := 0, 0
			for py in 0 ..< h {
				for px in 0 ..< w {
					gx, gy := lx + px, ly + py
					ra := false
					rx, ry := gx - rb.bearing, gy - (-rb.top)
					if rx >= 0 && rx < rb.width && ry >= 0 && ry < rb.height {
						ra = rb.alpha[ry * rb.width + rx] >= 128
					}
					fa := false
					fx, fy := gx - bx, gy - by
					if fx >= 0 && fx < bw && fy >= 0 && fy < bh {
						fa = bm.buffer[fy * pitch + fx] >= 128
					}
					if ra && fa do inter += 1
					if ra || fa do uni += 1
				}
			}
			sc := f64(inter) / f64(max(1, uni)) if uni > 0 else 1.0
			if inspect do fmt.printfln("%r  %.4f", r, sc)
			sum_iou += sc
			cnt += 1
		}
		if cnt > 0 {
			fmt.printfln("Retail bitmap comparison at 32 px: mean alphanumeric IoU %.6f (%d glyphs)", sum_iou / f64(cnt), cnt)
		}
	}

	if check_props {
		_ = ft.set_pixel_size(face, 0, 256)
		gid := ft.get_char_index(face, FT_ULong('H'))
		if ft.load_glyph(face, gid, 0) == 0 && ft.render_glyph(face.glyph, 0) == 0 {
			bm := face.glyph.bitmap
			left := int(face.glyph.bitmap_left)
			top := int(face.glyph.bitmap_top)
			bw, bh := int(bm.width), int(bm.rows)
			pitch := int(bm.pitch)
			row_y := top - 45
			col_x := 96 - left
			if row_y >= 0 && row_y < bh && col_x >= 0 && col_x < bw {
				vsum, hsum := 0.0, 0.0
				for x in 0 ..< bw do vsum += f64(bm.buffer[row_y * pitch + x])
				for y in 0 ..< bh do hsum += f64(bm.buffer[y * pitch + col_x])
				vert := vsum / (2.0 * 255.0)
				horz := hsum / 255.0
				fmt.printfln("256 px H stems: vertical %.2f px, horizontal %.2f px", vert, horz)
			}
		}
	}
	return true
}

render_preview :: proc(out_path: string, otf: []u8) -> bool {
	ft, ok := load_ft()
	if !ok do return false
	lib: rawptr
	if ft.init(&lib) != 0 do return false
	defer _ = ft.done(lib)
	face: ^FT_FaceRec
	if ft.new_mem_face(lib, raw_data(otf), libc.long(len(otf)), 0, &face) != 0 do return false
	defer _ = ft.done_face(face)
	_ = ft.set_pixel_size(face, 0, 4 * MASTER)

	phrase := "i j i j ii jj CUSTOM GAMES"
	pen_x := 24
	w := 24 + len(phrase) * 90 + 24
	h := 4 * MASTER + 80
	baseline := 4 * MASTER + 16
	rgb := make([]u8, w * h * 3, context.temp_allocator)
	for i := 0; i < w * h; i += 1 {
		rgb[i * 3 + 0] = 19; rgb[i * 3 + 1] = 25; rgb[i * 3 + 2] = 32
	}
	for r in phrase {
		gid := ft.get_char_index(face, FT_ULong(r))
		if ft.load_glyph(face, gid, 0) != 0 || ft.render_glyph(face.glyph, 0) != 0 do continue
		bm := face.glyph.bitmap
		ox := pen_x + int(face.glyph.bitmap_left)
		oy := baseline - int(face.glyph.bitmap_top)
		for y in 0 ..< int(bm.rows) {
			dy := oy + y
			if dy < 0 || dy >= h do continue
			for x in 0 ..< int(bm.width) {
				dx := ox + x
				if dx < 0 || dx >= w do continue
				a := f64(bm.buffer[y * int(bm.pitch) + x]) / 255.0
				idx := (dy * w + dx) * 3
				rgb[idx + 0] = u8(f64(rgb[idx + 0]) * (1 - a) + 240.0 * a)
				rgb[idx + 1] = u8(f64(rgb[idx + 1]) * (1 - a) + 243.0 * a)
				rgb[idx + 2] = u8(f64(rgb[idx + 2]) * (1 - a) + 245.0 * a)
			}
		}
		pen_x += int(face.glyph.advance.x >> 6)
	}
	return write_png_rgb(out_path, w, h, rgb)
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: fontgen <conduit|tvnord> [--repo DIR] [--package PATH] [--output PATH] [--verify-only] [--inspect] [--preview FILE.png]")
		os.exit(2)
	}
	sub := os.args[1]
	repo := find_repo_root()
	pkg_path := ""
	out_path := ""
	preview_path := ""
	verify_only := false
	inspect := false

	for i := 2; i < len(os.args); i += 1 {
		a := os.args[i]
		if a == "--repo" && i + 1 < len(os.args) { i += 1; repo = os.args[i] }
		else if a == "--package" && i + 1 < len(os.args) { i += 1; pkg_path = os.args[i] }
		else if a == "--output" && i + 1 < len(os.args) { i += 1; out_path = os.args[i] }
		else if a == "--preview" && i + 1 < len(os.args) { i += 1; preview_path = os.args[i] }
		else if a == "--verify-only" { verify_only = true }
		else if a == "--inspect" { inspect = true }
	}

	switch sub {
	case "conduit":
		if out_path == "" do out_path = pjoin({repo, "port", "data", "fonts", "halo3.otf"})
		if pkg_path == "" {
			cand := pjoin({repo, "local", "h3disc", "maps", "fonts", "font_package.bin"})
			if os.exists(cand) {
				pkg_path = cand
			} else if home := os.get_env("HOME", context.temp_allocator); home != "" {
				pkg_path = pjoin({home, ".local", "share", "halo3", "disc", "maps", "fonts", "font_package.bin"})
			}
		}
		retail_ptr: ^Strike = nil
		retail_val: Strike
		if pkg_path != "" && os.exists(pkg_path) {
			strikes, err := read_retail_package(pkg_path)
			if err != "" {
				fmt.eprintfln("fontgen: %s", err)
				os.exit(1)
			}
			if st, ok := strikes["conduit-32"]; ok {
				retail_val = st
				retail_ptr = &retail_val
			}
		} else if !verify_only {
			fmt.eprintfln("fontgen: retail font_package.bin required to build conduit (not found at %s)", pkg_path)
			os.exit(1)
		}

		data: []u8
		if verify_only {
			b, err := os.read_entire_file(out_path, context.allocator)
			if err != nil { fmt.eprintfln("fontgen: cannot read %s", out_path); os.exit(1) }
			data = b
		} else {
			data = build_conduit_otf(retail_ptr)
		}
		conduit_sizes := [5]int{16, 18, 23, 32, 128}
		if !verify_otf(data, "Halo 3 Conduit", retail_ptr, conduit_sizes[:], inspect, true) {
			os.exit(1)
		}
		if !verify_only {
			if os.write_entire_file(out_path, data) != nil {
				fmt.eprintfln("fontgen: failed to write %s", out_path)
				os.exit(1)
			}
		}
		if preview_path != "" {
			if !render_preview(preview_path, data) {
				fmt.eprintfln("fontgen: failed to write preview %s", preview_path)
				os.exit(1)
			}
		}
		fmt.printfln("%s: %d characters, %d bytes", filepath.base(out_path), len(all_chars(context.temp_allocator)), len(data))

	case "tvnord":
		if out_path == "" do out_path = pjoin({repo, "port", "data", "fonts", "halo3_tvnord.otf"})
		data: []u8
		if verify_only {
			b, err := os.read_entire_file(out_path, context.allocator)
			if err != nil { fmt.eprintfln("fontgen: cannot read %s", out_path); os.exit(1) }
			data = b
		} else {
			data = build_tvnord_otf()
		}
		tv_sizes := [4]int{14, 18, 32, 128}
		if !verify_otf(data, "Halo 3 TV Nord", nil, tv_sizes[:], inspect, false) {
			os.exit(1)
		}
		if !verify_only {
			if os.write_entire_file(out_path, data) != nil {
				fmt.eprintfln("fontgen: failed to write %s", out_path)
				os.exit(1)
			}
		}
		fmt.printfln("%s: %d characters, %d bytes", filepath.base(out_path), len(all_chars(context.temp_allocator)), len(data))

	case:
		fmt.eprintfln("unknown subcommand: %s", sub)
		os.exit(2)
	}
}
