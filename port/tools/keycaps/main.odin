#+feature dynamic-literals
// port/tools/keycaps/main.odin:
// Generates deterministic SVG menu keycaps and bakes keycaps.bin + keycaps.inc.
// Uses FreeType (via dlopen) + Inkscape or resvg + core:image/png + core:crypto/hash (SHA-256)
// to generate deterministic SVG menu keycaps and bake keycaps.bin + keycaps.inc.
//
// Usage:
//   keycaps pack <output_dir>
//   keycaps svg <label> <color> <output.svg>
package main

import libc "core:c"
import "core:crypto/hash"
import "core:encoding/endian"
import "core:fmt"
import "core:image/png"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "core:time"

pjoin :: proc(elems: []string, allocator := context.allocator) -> string {
	s, _ := filepath.join(elems, allocator)
	return s
}

img_pixels :: proc(p: $T) -> []u8 {
	when T == [dynamic]u8 {
		return p[:]
	} else {
		return p.buf[:]
	}
}

find_font_path :: proc(explicit: string) -> string {
	if len(explicit) > 0 { return explicit }
	if env := os.get_env("HALO3_PORT", context.temp_allocator); len(env) > 0 {
		p := pjoin({env, "data", "fonts", "halo3_body.otf"}, context.temp_allocator)
		if os.exists(p) { return p }
	}
	cur, err := os.get_working_directory(context.temp_allocator)
	if err == nil {
		for {
			p := pjoin({cur, "port", "data", "fonts", "halo3_body.otf"}, context.temp_allocator)
			if os.exists(p) { return p }
			parent := filepath.dir(cur)
			if parent == cur || len(parent) == 0 { break }
			cur = parent
		}
	}
	if os.exists("/src/port/data/fonts/halo3_body.otf") {
		return "/src/port/data/fonts/halo3_body.otf"
	}
	return "port/data/fonts/halo3_body.otf"
}

foreign import dl "system:dl"
@(default_calling_convention = "c")
foreign dl {
	dlopen  :: proc(filename: cstring, flags: libc.int) -> rawptr ---
	dlsym   :: proc(handle: rawptr, symbol: cstring) -> rawptr ---
}

RTLD_LAZY :: libc.int(1)

// FreeType 2 minimal C ABI (x86_64 LP64)
FT_Pos   :: libc.long
FT_Long  :: libc.long
FT_ULong :: libc.ulong
FT_Error :: libc.int
FT_Vector :: struct { x, y: FT_Pos }

FT_Outline :: struct {
	n_contours: libc.short,
	n_points:   libc.short,
	points:     ^FT_Vector,
	tags:       ^u8,
	contours:   ^libc.short,
	flags:      libc.int,
}

FT_Glyph_Metrics :: struct {
	width, height, horiBearingX, horiBearingY, horiAdvance, vertBearingX, vertBearingY, vertAdvance: FT_Pos,
}

FT_Outline_MoveToFunc  :: #type proc "c" (to: ^FT_Vector, user: rawptr) -> libc.int
FT_Outline_LineToFunc  :: #type proc "c" (to: ^FT_Vector, user: rawptr) -> libc.int
FT_Outline_ConicToFunc :: #type proc "c" (ctrl, to: ^FT_Vector, user: rawptr) -> libc.int
FT_Outline_CubicToFunc :: #type proc "c" (c1, c2, to: ^FT_Vector, user: rawptr) -> libc.int

FT_Outline_Funcs :: struct {
	move_to:  FT_Outline_MoveToFunc,
	line_to:  FT_Outline_LineToFunc,
	conic_to: FT_Outline_ConicToFunc,
	cubic_to: FT_Outline_CubicToFunc,
	shift:    libc.int,
	delta:    FT_Pos,
}

FT_LOAD_NO_SCALE :: libc.int(1 << 0)

FT_Api :: struct {
	init:           proc "c" (lib: ^rawptr) -> FT_Error,
	done:           proc "c" (lib: rawptr) -> FT_Error,
	new_face:       proc "c" (lib: rawptr, path: cstring, idx: FT_Long, face: ^rawptr) -> FT_Error,
	done_face:      proc "c" (face: rawptr) -> FT_Error,
	get_char_index: proc "c" (face: rawptr, charcode: FT_ULong) -> libc.uint,
	load_glyph:     proc "c" (face: rawptr, glyph_index: libc.uint, load_flags: libc.int) -> FT_Error,
	decompose:      proc "c" (outline: ^FT_Outline, funcs: ^FT_Outline_Funcs, user: rawptr) -> FT_Error,
	get_glyph:      proc "c" (slot: rawptr, aglyph: ^rawptr) -> FT_Error,
	done_glyph:     proc "c" (glyph: rawptr),
	glyph_get_cbox: proc "c" (glyph: rawptr, bbox_mode: libc.uint, acbox: ^[4]FT_Pos),
	get_advance:    proc "c" (face: rawptr, gindex: libc.uint, load_flags: libc.int, padvance: ^FT_Pos) -> FT_Error,
}

// FT_OutlineGlyphRec layout (stable public FreeType ABI):
//   FT_GlyphRec: library(ptr), clazz(ptr), format(u32 + pad4), advance(FT_Vector: 2x long) -> 32 bytes
//   FT_Outline outline starts at offset 32 (40 bytes)
FT_OutlineGlyphRec :: struct {
	library: rawptr,
	clazz:   rawptr,
	format:  u32,
	_pad:    u32,
	advance: FT_Vector,
	outline: FT_Outline,
}

// Extract glyph slot pointer from FT_FaceRec via FT_Get_Glyph? Even simpler:
// Read OS/2 sCapHeight directly from OTF SFNT table, and find FT_FaceRec.glyph (stable offset 152 on x86_64)
// OR use FT_Load_Glyph + FT_FaceRec.glyph! Wait: let's verify FT_FaceRec.glyph offset safely by checking
// the exact FreeType header layout on Linux x86_64:
//   num_faces(8) face_index(8) face_flags(8) style_flags(8) num_glyphs(8) family_name(8) style_name(8)
//   num_fixed_sizes(4+4) available_sizes(8) num_charmaps(4+4) charmaps(8) generic(16)
//   bbox(32) units_per_EM(2) ascender(2) descender(2) height(2) max_advance_width(2) max_advance_height(2)
//   underline_position(2) underline_thickness(2) -> offset 152: glyph (FT_GlyphSlot)
// Let's declare FT_FaceRec_Head cleanly!
FT_FaceRec_Head :: struct {
	num_faces, face_index, face_flags, style_flags, num_glyphs: FT_Long,
	family_name, style_name:                                    cstring,
	num_fixed_sizes:                                            libc.int,
	available_sizes:                                            rawptr,
	num_charmaps:                                               libc.int,
	charmaps:                                                   rawptr,
	generic_data:                                               rawptr,
	generic_finalizer:                                          rawptr,
	bbox:                                                       [4]FT_Pos,
	units_per_EM:                                               u16,
	ascender, descender, height, max_adv_w, max_adv_h, ul_pos, ul_thick: i16,
	glyph:                                                      rawptr,
}

load_ft :: proc() -> (FT_Api, bool) {
	h: rawptr
	if path := os.get_env("HALO3_FREETYPE", context.temp_allocator); path != "" {
		h = dlopen(strings.clone_to_cstring(path, context.temp_allocator), RTLD_LAZY)
	}
	for lib in ([?]cstring{"libfreetype.dylib", "/opt/homebrew/lib/libfreetype.dylib", "libfreetype.so.6", "libfreetype.so", "/usr/lib/x86_64-linux-gnu/libfreetype.so.6"}) {
		if h != nil do break
		h = dlopen(lib, RTLD_LAZY)
	}
	if h == nil do return {}, false
	api := FT_Api{
		init = auto_cast dlsym(h, "FT_Init_FreeType"),
		done = auto_cast dlsym(h, "FT_Done_FreeType"),
		new_face = auto_cast dlsym(h, "FT_New_Face"),
		done_face = auto_cast dlsym(h, "FT_Done_Face"),
		get_char_index = auto_cast dlsym(h, "FT_Get_Char_Index"),
		load_glyph = auto_cast dlsym(h, "FT_Load_Glyph"),
		decompose = auto_cast dlsym(h, "FT_Outline_Decompose"),
		get_glyph = auto_cast dlsym(h, "FT_Get_Glyph"),
		done_glyph = auto_cast dlsym(h, "FT_Done_Glyph"),
		glyph_get_cbox = auto_cast dlsym(h, "FT_Glyph_Get_CBox"),
		get_advance = auto_cast dlsym(h, "FT_Get_Advance"),
	}
	return api, (api.init != nil && api.decompose != nil && api.get_glyph != nil && api.get_advance != nil)
}

read_os2_cap_height :: proc(font_path: string) -> (int, bool) {
	data, err := os.read_entire_file(font_path, context.temp_allocator)
	if err != nil || len(data) < 12 do return 0, false
	num_tables, _ := endian.get_u16(data[4:6], .Big)
	for i in 0 ..< int(num_tables) {
		rec := 12 + i * 16
		if rec + 16 > len(data) do break
		if string(data[rec : rec + 4]) == "OS/2" {
			off, _ := endian.get_u32(data[rec + 8 : rec + 12], .Big)
			if int(off) + 90 <= len(data) {
				cap_h, _ := endian.get_i16(data[int(off) + 88 : int(off) + 90], .Big)
				return int(cap_h), true
			}
		}
	}
	return 0, false
}

SvgBuildCtx :: struct {
	sb:       ^strings.Builder,
	has_open: bool,
	has_box:  bool,
	min_x:    f64,
	max_x:    f64,
	cur:      [2]f64,
}

ctx_pt :: proc(ctx: ^SvgBuildCtx, x, y: f64) {
	if !ctx.has_box {
		ctx.min_x = x; ctx.max_x = x; ctx.has_box = true
	} else {
		if x < ctx.min_x do ctx.min_x = x
		if x > ctx.max_x do ctx.max_x = x
	}
}

ft_move_to :: proc "c" (to: ^FT_Vector, user: rawptr) -> libc.int {
	context = {}
	ctx := (^SvgBuildCtx)(user)
	if ctx.has_open do strings.write_byte(ctx.sb, 'Z')
	x, y := f64(to.x), f64(to.y)
	fmt.sbprintf(ctx.sb, "M%v %v", to.x, to.y)
	ctx.cur = {x, y}
	ctx.has_open = true
	ctx_pt(ctx, x, y)
	return 0
}

ft_line_to :: proc "c" (to: ^FT_Vector, user: rawptr) -> libc.int {
	context = {}
	ctx := (^SvgBuildCtx)(user)
	x, y := f64(to.x), f64(to.y)
	fmt.sbprintf(ctx.sb, "L%v %v", to.x, to.y)
	ctx.cur = {x, y}
	ctx_pt(ctx, x, y)
	return 0
}

ft_conic_to :: proc "c" (ctrl, to: ^FT_Vector, user: rawptr) -> libc.int {
	context = {}
	ctx := (^SvgBuildCtx)(user)
	x, y := f64(to.x), f64(to.y)
	fmt.sbprintf(ctx.sb, "Q%v %v %v %v", ctrl.x, ctrl.y, to.x, to.y)
	ctx_pt(ctx, f64(ctrl.x), f64(ctrl.y))
	ctx_pt(ctx, x, y)
	ctx.cur = {x, y}
	return 0
}

ft_cubic_to :: proc "c" (c1, c2, to: ^FT_Vector, user: rawptr) -> libc.int {
	context = {}
	ctx := (^SvgBuildCtx)(user)
	x, y := f64(to.x), f64(to.y)
	fmt.sbprintf(ctx.sb, "C%v %v %v %v %v %v", c1.x, c1.y, c2.x, c2.y, to.x, to.y)
	ctx_pt(ctx, f64(c1.x), f64(c1.y))
	ctx_pt(ctx, f64(c2.x), f64(c2.y))
	ctx_pt(ctx, x, y)
	ctx.cur = {x, y}
	return 0
}

Palette :: struct {
	rim, skirt, highlight, base, ink: string,
}

COLORS := [5]string{"silver", "green", "red", "blue", "gold"}
PALETTES := [5]Palette{
	{"#f2f6f8", "#606e7e", "#e4e9eb", "#acb7c1", "#253547"},
	{"#9acb79", "#284626", "#445f37", "#263e24", "#dbf7c5"},
	{"#f1847b", "#612c32", "#80403d", "#4f2529", "#ffe0d9"},
	{"#80b6e9", "#284664", "#395d84", "#223d5d", "#d5ecff"},
	{"#efc656", "#71501d", "#876622", "#553c14", "#fff1b7"},
}

palette_by_name :: proc(name: string) -> (Palette, bool) {
	for c, i in COLORS {
		if c == name do return PALETTES[i], true
	}
	return {}, false
}

xml_escape :: proc(s: string, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(allocator)
	for ch in s {
		switch ch {
		case '&':  strings.write_string(&sb, "&amp;")
		case '<':  strings.write_string(&sb, "&lt;")
		case '>':  strings.write_string(&sb, "&gt;")
		case '"':  strings.write_string(&sb, "&quot;")
		case '\'': strings.write_string(&sb, "&#x27;")
		case:      strings.write_rune(&sb, ch)
		}
	}
	return strings.to_string(sb)
}

generate_keycap_svg :: proc(api: ^FT_Api, face: rawptr, cap_height: int, label: string, pal: Palette, allocator := context.temp_allocator) -> (string, int, string) {
	if strings.trim_space(label) == "" do return "", 0, "A keycap needs a visible legend"

	funcs := FT_Outline_Funcs{
		move_to = ft_move_to,
		line_to = ft_line_to,
		conic_to = ft_conic_to,
		cubic_to = ft_cubic_to,
	}

	paths_sb := strings.builder_make(context.temp_allocator)
	left: f64 = 1e30
	right: f64 = -1e30
	advance := 0
	face_h := (^FT_FaceRec_Head)(face)

	for ch in label {
		gid := api.get_char_index(face, FT_ULong(ch))
		if gid == 0 do return "", 0, fmt.tprintf("Missing font outline for '%r'", ch)
		if api.load_glyph(face, gid, FT_LOAD_NO_SCALE) != 0 do return "", 0, "FT_Load_Glyph failed"
		glyph_ptr: rawptr
		if api.get_glyph(face_h.glyph, &glyph_ptr) != 0 do return "", 0, "FT_Get_Glyph failed"
		og := (^FT_OutlineGlyphRec)(glyph_ptr)

		cbox: [4]FT_Pos
		api.glyph_get_cbox(glyph_ptr, 0, &cbox) // FT_GLYPH_BBOX_UNSCALED = 0

		d_sb := strings.builder_make(context.temp_allocator)
		sctx := SvgBuildCtx{sb = &d_sb}
		_ = api.decompose(&og.outline, &funcs, &sctx)
		if sctx.has_open do strings.write_byte(&d_sb, 'Z')
		api.done_glyph(glyph_ptr)

		if sctx.has_box {
			x0 := f64(cbox[0])
			x1 := f64(cbox[2])
			left = min(left, f64(advance) + x0)
			right = max(right, f64(advance) + x1)
			fmt.sbprintf(&paths_sb, `<path transform="translate(%d)" d="%s"/>`, advance, strings.to_string(d_sb))
		}

		adv: FT_Pos
		_ = api.get_advance(face, gid, FT_LOAD_NO_SCALE, &adv)
		advance += int(adv)
	}

	scale := 14.0 / f64(cap_height)
	width := max(28, int(math.round((right - left) * scale + 13.0)))
	x := (f64(width) - (right + left) * scale) / 2.0
	baseline := 19

	svg := fmt.aprintf(
		"<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"28\" viewBox=\"0 0 %d 28\">\n"+
		"  <title>%s key</title>\n"+
		"  <defs>\n"+
		"    <linearGradient id=\"rim\" x2=\"0\" y2=\"1\" gradientUnits=\"objectBoundingBox\">\n"+
		"      <stop stop-color=\"%s\"/><stop offset=\".70\" stop-color=\"%s\"/>\n"+
		"    </linearGradient>\n"+
		"    <linearGradient id=\"face\" x2=\"0\" y2=\"1\" gradientUnits=\"objectBoundingBox\">\n"+
		"      <stop stop-color=\"%s\"/><stop offset=\"1\" stop-color=\"%s\"/>\n"+
		"    </linearGradient>\n"+
		"  </defs>\n"+
		"  <rect x=\".5\" y=\"1\" width=\"%d\" height=\"26\" rx=\"5.5\" fill=\"url(#rim)\" stroke=\"#070d14\" stroke-width=\".8\"/>\n"+
		"  <rect x=\"1.75\" y=\"2.25\" width=\"%.1f\" height=\"21.8\" rx=\"4.3\" fill=\"url(#face)\" stroke=\"%s\" stroke-width=\".8\"/>\n"+
		"  <g fill=\"%s\" transform=\"translate(%.9f %d) scale(%.12f %.12f)\">\n"+
		"    %s\n"+
		"  </g>\n"+
		"</svg>\n",
		width, width, xml_escape(label),
		pal.rim, pal.skirt, pal.highlight, pal.base,
		width - 1, f64(width) - 3.5, pal.rim,
		pal.ink, x, baseline, scale, -scale,
		strings.to_string(paths_sb),
		allocator = allocator,
	)
	return svg, width, ""
}

// ---- Lanczos-3 premultiplied-alpha downsampler + ARGB4444 RLE packer ----

lanczos3 :: proc(x: f64) -> f64 {
	ax := math.abs(x)
	if ax < 1e-9 do return 1.0
	if ax >= 3.0 do return 0.0
	px := math.PI * ax
	return (math.sin(px) / px) * (math.sin(px / 3.0) / (px / 3.0))
}

resize_rgba_lanczos :: proc(src: []u8, sw_full, sx0, sy0, sw, sh, dw, dh: int, allocator := context.temp_allocator) -> []u8 {
	// Separable horizontal then vertical Lanczos-3 with premultiplied alpha (matching Pillow Resampling.LANCZOS)
	tmp := make([][4]f64, dw * sh, context.temp_allocator)
	scale_x := f64(sw) / f64(dw)
	sup_x := 3.0 * max(1.0, scale_x)
	for dy in 0 ..< sh {
		for dx in 0 ..< dw {
			center := (f64(dx) + 0.5) * scale_x - 0.5
			x0 := max(0, int(math.floor(center - sup_x)))
			x1 := min(sw - 1, int(math.ceil(center + sup_x)))
			acc: [4]f64
			wsum := 0.0
			for sx := x0; sx <= x1; sx += 1 {
				w := lanczos3((f64(sx) - center) / max(1.0, scale_x))
				off := ((sy0 + dy) * sw_full + (sx0 + sx)) * 4
				a := f64(src[off + 3]) / 255.0
				acc[0] += f64(src[off]) * a * w
				acc[1] += f64(src[off + 1]) * a * w
				acc[2] += f64(src[off + 2]) * a * w
				acc[3] += f64(src[off + 3]) * w
				wsum += w
			}
			if wsum != 0 {
				tmp[dy * dw + dx] = {acc[0] / wsum, acc[1] / wsum, acc[2] / wsum, acc[3] / wsum}
			}
		}
	}

	out := make([]u8, dw * dh * 4, allocator)
	scale_y := f64(sh) / f64(dh)
	sup_y := 3.0 * max(1.0, scale_y)
	for dy in 0 ..< dh {
		center := (f64(dy) + 0.5) * scale_y - 0.5
		y0 := max(0, int(math.floor(center - sup_y)))
		y1 := min(sh - 1, int(math.ceil(center + sup_y)))
		for dx in 0 ..< dw {
			acc: [4]f64
			wsum := 0.0
			for sy := y0; sy <= y1; sy += 1 {
				w := lanczos3((f64(sy) - center) / max(1.0, scale_y))
				p := tmp[sy * dw + dx]
				acc[0] += p[0] * w
				acc[1] += p[1] * w
				acc[2] += p[2] * w
				acc[3] += p[3] * w
				wsum += w
			}
			doff := (dy * dw + dx) * 4
			if wsum != 0 {
				af := clamp(acc[3] / wsum, 0.0, 255.0)
				a := af / 255.0
				if a > 1e-6 {
					out[doff] = u8(clamp(math.round((acc[0] / wsum) / a), 0.0, 255.0))
					out[doff + 1] = u8(clamp(math.round((acc[1] / wsum) / a), 0.0, 255.0))
					out[doff + 2] = u8(clamp(math.round((acc[2] / wsum) / a), 0.0, 255.0))
				}
				out[doff + 3] = u8(math.round(af))
			}
		}
	}
	return out
}

pack_argb4444 :: proc(rgba: []u8, w, h: int, allocator := context.temp_allocator) -> []u8 {
	out := make([dynamic]u8, 0, w * h, allocator)
	n := w * h
	i := 0
	to_px :: proc(rgba: []u8, idx: int) -> u16 {
		o := idx * 4
		a := rgba[o + 3]
		if a < 16 do return 0
		return (u16(a >> 4) << 12) | (u16(rgba[o] >> 4) << 8) | (u16(rgba[o + 1] >> 4) << 4) | u16(rgba[o + 2] >> 4)
	}
	for i < n {
		px := to_px(rgba, i)
		j := i + 1
		for j < n && to_px(rgba, j) == px do j += 1
		count := j - i
		alpha4 := px >> 12
		if alpha4 == 0 || alpha4 == 15 {
			if px != 0 {
				append(&out, 0, u8(px >> 8), u8(px & 0xff))
				count -= 1
			}
			for count > 0 {
				chunk := min(count, 63)
				append(&out, u8(chunk) | (64 if px != 0 else 0))
				count -= chunk
			}
		} else {
			for _ in 0 ..< count {
				append(&out, 0, u8(px >> 8), u8(px & 0xff))
			}
		}
		i = j
	}
	return out[:]
}

make_labels :: proc(allocator := context.allocator) -> []string {
	list := make([dynamic]string, 0, 100, allocator)
	for ch := 'A'; ch <= 'Z'; ch += 1 do append(&list, fmt.aprintf("%r", ch, allocator = allocator))
	for ch := '0'; ch <= '9'; ch += 1 do append(&list, fmt.aprintf("%r", ch, allocator = allocator))
	for i in 1 ..= 12 do append(&list, fmt.aprintf("F%d", i, allocator = allocator))
	for s in ([]string{
		"Esc", "Tab", "Space", "Enter", "Bksp", "Up", "Down", "Left", "Right",
		"Shift", "RShift", "Ctrl", "RCtrl", "Alt", "RAlt",
		"Caps", "Home", "End", "Ins", "Del", "PgUp", "PgDn",
		"LMB", "RMB", "MMB", "M4", "M5", "WheelUp", "WheelDn", "Wheel", "Mouse",
		"`", "-", "=", "[", "]", "\\", ";", "'", ",", ".", "/",
	}) {
		append(&list, s)
	}
	slice.sort(list[:])
	return list[:]
}

HEIGHTS := [5]int{14, 21, 24, 32, 42}

cmd_pack :: proc(api: ^FT_Api, face: rawptr, cap_height: int, output_dir: string) -> int {
	labels := make_labels(context.temp_allocator)
	assert(len(labels) <= 128)

	svgs := make([]string, len(labels), context.temp_allocator)
	widths := make([]int, len(labels), context.temp_allocator)
	tile := 0
	for lbl, i in labels {
		svg, w, err := generate_keycap_svg(api, face, cap_height, lbl, PALETTES[0], context.temp_allocator)
		if err != "" { fmt.eprintln("keycaps:", err); return 1 }
		svgs[i] = svg
		widths[i] = w
		if w > tile do tile = w
	}

	sheet_sb := strings.builder_make(context.temp_allocator)
	sheet_w := tile * len(COLORS)
	sheet_h := 28 * len(labels)
	fmt.sbprintf(&sheet_sb, `<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d">`, sheet_w, sheet_h)
	for _, i in labels {
		for ci in 0 ..< len(COLORS) {
			svg := svgs[i]
			if ci > 0 {
				p0, pc := PALETTES[0], PALETTES[ci]
				svg, _ = strings.replace_all(svg, p0.rim, pc.rim, context.temp_allocator)
				svg, _ = strings.replace_all(svg, p0.skirt, pc.skirt, context.temp_allocator)
				svg, _ = strings.replace_all(svg, p0.highlight, pc.highlight, context.temp_allocator)
				svg, _ = strings.replace_all(svg, p0.base, pc.base, context.temp_allocator)
				svg, _ = strings.replace_all(svg, p0.ink, pc.ink, context.temp_allocator)
			}
			svg, _ = strings.replace_all(svg, `id="rim"`, fmt.tprintf(`id="r%d_%d"`, i, ci), context.temp_allocator)
			svg, _ = strings.replace_all(svg, `#rim)`, fmt.tprintf(`#r%d_%d)`, i, ci), context.temp_allocator)
			svg, _ = strings.replace_all(svg, `id="face"`, fmt.tprintf(`id="f%d_%d"`, i, ci), context.temp_allocator)
			svg, _ = strings.replace_all(svg, `#face)`, fmt.tprintf(`#f%d_%d)`, i, ci), context.temp_allocator)
			fmt.sbprintf(&sheet_sb, `<g transform="translate(%d %d)">%s</g>`, tile * ci, 28 * i, svg)
		}
	}
	strings.write_string(&sheet_sb, "</svg>")

	tmp_dir := fmt.tprintf("/tmp/h3_keycaps_%d_%d", posix.getpid(), time.now()._nsec % 100000)
	_ = os.make_directory_all(tmp_dir)
	defer _ = os.remove_all(tmp_dir)
	src_svg := pjoin({tmp_dir, "sheet.svg"}, context.temp_allocator)
	dst_png := pjoin({tmp_dir, "sheet.png"}, context.temp_allocator)
	_ = os.write_entire_file(src_svg, transmute([]u8)strings.to_string(sheet_sb))

	st, _, stderr, perr := os.process_exec({
		command = {"inkscape", src_svg, fmt.tprintf("--export-width=%d", sheet_w * 3), fmt.tprintf("--export-filename=%s", dst_png)},
	}, context.temp_allocator)
	when ODIN_OS == .Darwin {
		if perr != nil {
			st, _, stderr, perr = os.process_exec({
				command = {"python3", "-c",
					"import resvg_py, sys, pathlib; pathlib.Path(sys.argv[2]).write_bytes(resvg_py.svg_to_bytes(svg_path=sys.argv[1], zoom=3))",
					src_svg, dst_png},
			}, context.temp_allocator)
		}
	}
	if perr != nil || st.exit_code != 0 {
		fmt.eprintfln("keycaps: SVG rendering failed (rc=%d %v): %s", st.exit_code, perr, string(stderr))
		return 1
	}

	master, png_err := png.load_from_file(dst_png, {.alpha_add_if_missing}, context.allocator)
	if png_err != nil {
		fmt.eprintfln("keycaps: failed to read %s: %v", dst_png, png_err)
		return 1
	}
	defer png.destroy(master)

	// Header: <HH (len(labels), len(HEIGHTS)) + bytes(HEIGHTS) + 12s*len(labels) + pad to 4
	hdr := make([dynamic]u8, 0, 2048)
	defer delete(hdr)
	b2: [2]u8
	endian.put_u16(b2[:], .Little, u16(len(labels))); append(&hdr, b2[0], b2[1])
	endian.put_u16(b2[:], .Little, u16(len(HEIGHTS))); append(&hdr, b2[0], b2[1])
	for h in HEIGHTS do append(&hdr, u8(h))
	for lbl in labels {
		slot: [12]u8
		copy(slot[:], lbl)
		append(&hdr, ..slot[:])
	}
	for len(hdr) % 4 != 0 do append(&hdr, 0)

	total_entries := len(HEIGHTS) * len(COLORS) * len(labels)
	offsets := make([dynamic]u32, 0, total_entries)
	defer delete(offsets)
	records := make([dynamic]u8, 0, 256 * 1024)
	defer delete(records)

	start := u32(len(hdr) + 4 * total_entries)
	for h in HEIGHTS {
		for ci in 0 ..< len(COLORS) {
			for i in 0 ..< len(labels) {
				w := widths[i]
				dw := int(math.round(f64(w * h) / 28.0))
				rgba := resize_rgba_lanczos(img_pixels(master.pixels), master.width, 3 * tile * ci, 84 * i, 3 * w, 84, dw, h, context.temp_allocator)
				pixels := pack_argb4444(rgba, dw, h, context.temp_allocator)
				append(&offsets, start + u32(len(records)))
				rec_hdr: [12]u8
				endian.put_i16(rec_hdr[0:2], .Little, i16(dw + 1))
				endian.put_u16(rec_hdr[2:4], .Little, u16(len(pixels)))
				endian.put_i16(rec_hdr[4:6], .Little, i16(dw))
				endian.put_i16(rec_hdr[6:8], .Little, i16(h))
				endian.put_i16(rec_hdr[8:10], .Little, 0)
				endian.put_i16(rec_hdr[10:12], .Little, i16(math.round(f64(h) * 0.81)))
				append(&records, ..rec_hdr[:])
				append(&records, ..pixels)
				if len(records) % 2 != 0 do append(&records, 0)
			}
		}
	}

	pack := make([dynamic]u8, 0, len(hdr) + 4 * len(offsets) + len(records))
	defer delete(pack)
	append(&pack, ..hdr[:])
	for o in offsets {
		b4: [4]u8
		endian.put_u32(b4[:], .Little, o)
		append(&pack, ..b4[:])
	}
	append(&pack, ..records[:])

	_ = os.make_directory_all(output_dir)
	bin_path := pjoin({output_dir, "keycaps.bin"}, context.temp_allocator)
	inc_path := pjoin({output_dir, "keycaps.inc"}, context.temp_allocator)
	if os.write_entire_file(bin_path, pack[:]) != nil {
		fmt.eprintfln("keycaps: cannot write %s", bin_path)
		return 1
	}

	digest := hash.hash_bytes(.SHA256, pack[:], context.temp_allocator)
	hex_sb := strings.builder_make(context.temp_allocator)
	for b in digest do fmt.sbprintf(&hex_sb, "%02x", b)
	inc := fmt.tprintf("/* %s */\n#embed \"keycaps.bin\"\n", strings.to_string(hex_sb))
	if os.write_entire_file(inc_path, transmute([]u8)inc) != nil {
		fmt.eprintfln("keycaps: cannot write %s", inc_path)
		return 1
	}
	return 0
}

main :: proc() {
	font_override := ""
	args := make([dynamic]string, 0, len(os.args), context.temp_allocator)
	for i := 1; i < len(os.args); i += 1 {
		if os.args[i] == "--font" && i + 1 < len(os.args) {
			i += 1
			font_override = os.args[i]
		} else {
			append(&args, os.args[i])
		}
	}
	if len(args) < 1 {
		fmt.eprintln("usage: keycaps [--font halo3_body.otf] <pack OUTPUT_DIR | svg LABEL COLOR OUTPUT.svg>")
		os.exit(2)
	}
	font_path := find_font_path(font_override)
	cap_h, ok_cap := read_os2_cap_height(font_path)
	if !ok_cap || cap_h <= 0 {
		fmt.eprintfln("keycaps: cannot read OS/2 sCapHeight from %s", font_path)
		os.exit(1)
	}

	api, ok_ft := load_ft()
	if !ok_ft {
		fmt.eprintln("keycaps: FreeType not found (set HALO3_FREETYPE to the library file)")
		os.exit(1)
	}
	ft_lib: rawptr
	if api.init(&ft_lib) != 0 { fmt.eprintln("keycaps: FT_Init_FreeType failed"); os.exit(1) }
	defer _ = api.done(ft_lib)

	face: rawptr
	cfont := strings.clone_to_cstring(font_path, context.temp_allocator)
	if api.new_face(ft_lib, cfont, 0, &face) != 0 { fmt.eprintfln("keycaps: FT_New_Face(%s) failed", font_path); os.exit(1) }
	defer _ = api.done_face(face)

	switch args[0] {
	case "pack":
		if len(args) < 2 { fmt.eprintln("usage: keycaps pack <output_dir>"); os.exit(2) }
		os.exit(cmd_pack(&api, face, cap_h, args[1]))
	case "svg":
		if len(args) < 4 { fmt.eprintln("usage: keycaps svg <label> <color> <output.svg>"); os.exit(2) }
		pal, ok_p := palette_by_name(args[2])
		if !ok_p { fmt.eprintfln("unknown color: %s", args[2]); os.exit(2) }
		svg, _, err := generate_keycap_svg(&api, face, cap_h, args[1], pal, context.temp_allocator)
		if err != "" { fmt.eprintln(err); os.exit(1) }
		if os.write_entire_file(args[3], transmute([]u8)svg) != nil { os.exit(1) }
		os.exit(0)
	case:
		// Support single-argument shorthand `keycaps <output_dir>`
		os.exit(cmd_pack(&api, face, cap_h, args[0]))
	}
}
