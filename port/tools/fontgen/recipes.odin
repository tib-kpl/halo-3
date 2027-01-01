#+feature dynamic-literals
package main

import "core:fmt"
import "core:math"
import "core:strings"

EXTENDED_STR :: "ıŁłŒœŠšŸŽžƒˆˇˉ˘˙˚˛˜˝ΔΩμπ‐–—‘’‚“”„†‡•…‰‹›⁄€™Ω∂∆∏∑−∕∙√∞∫≈≠≤≥⋲◊☐☑ﬁﬂ"

all_base_chars :: proc(allocator := context.allocator) -> [dynamic]rune {
	out := make([dynamic]rune, 0, 191, allocator)
	for c in 32 ..< 127 do append(&out, rune(c))
	for c in 160 ..< 256 do append(&out, rune(c))
	return out
}

all_extended_chars :: proc(allocator := context.allocator) -> [dynamic]rune {
	out := make([dynamic]rune, 0, 68, allocator)
	for r in EXTENDED_STR do append(&out, r)
	return out
}

all_chars :: proc(allocator := context.allocator) -> [dynamic]rune {
	out := all_base_chars(allocator)
	for r in EXTENDED_STR do append(&out, r)
	return out
}

glyph_name :: proc(r: rune, allocator := context.temp_allocator) -> string {
	switch r {
	case ' ': return "space"
	case '!': return "exclam"
	case '"': return "quotedbl"
	case '#': return "numbersign"
	case '$': return "dollar"
	case '%': return "percent"
	case '&': return "ampersand"
	case '\'': return "quotesingle"
	case '(': return "parenleft"
	case ')': return "parenright"
	case '*': return "asterisk"
	case '+': return "plus"
	case ',': return "comma"
	case '-': return "hyphen"
	case '.': return "period"
	case '/': return "slash"
	case '0': return "zero"
	case '1': return "one"
	case '2': return "two"
	case '3': return "three"
	case '4': return "four"
	case '5': return "five"
	case '6': return "six"
	case '7': return "seven"
	case '8': return "eight"
	case '9': return "nine"
	case ':': return "colon"
	case ';': return "semicolon"
	case '<': return "less"
	case '=': return "equal"
	case '>': return "greater"
	case '?': return "question"
	case '@': return "at"
	case '[': return "bracketleft"
	case '\\': return "backslash"
	case ']': return "bracketright"
	case '^': return "asciicircum"
	case '_': return "underscore"
	case '`': return "grave"
	case '{': return "braceleft"
	case '|': return "bar"
	case '}': return "braceright"
	case '~': return "asciitilde"
	}
	if (r >= 'A' && r <= 'Z') || (r >= 'a' && r <= 'z') {
		buf := [1]u8{u8(r)}
		return strings.clone(string(buf[:]), allocator)
	}
	return fmt.aprintf("uni%04X", u32(r), allocator = allocator)
}

nfd_decompose :: proc(r: rune) -> (base: rune, mark: rune, ok: bool) {
	switch r {
	case 'À': return 'A', 0x0300, true
	case 'Á': return 'A', 0x0301, true
	case 'Â': return 'A', 0x0302, true
	case 'Ã': return 'A', 0x0303, true
	case 'Ä': return 'A', 0x0308, true
	case 'Å': return 'A', 0x030A, true
	case 'Ç': return 'C', 0x0327, true
	case 'È': return 'E', 0x0300, true
	case 'É': return 'E', 0x0301, true
	case 'Ê': return 'E', 0x0302, true
	case 'Ë': return 'E', 0x0308, true
	case 'Ì': return 'I', 0x0300, true
	case 'Í': return 'I', 0x0301, true
	case 'Î': return 'I', 0x0302, true
	case 'Ï': return 'I', 0x0308, true
	case 'Ñ': return 'N', 0x0303, true
	case 'Ò': return 'O', 0x0300, true
	case 'Ó': return 'O', 0x0301, true
	case 'Ô': return 'O', 0x0302, true
	case 'Õ': return 'O', 0x0303, true
	case 'Ö': return 'O', 0x0308, true
	case 'Ù': return 'U', 0x0300, true
	case 'Ú': return 'U', 0x0301, true
	case 'Û': return 'U', 0x0302, true
	case 'Ü': return 'U', 0x0308, true
	case 'Ý': return 'Y', 0x0301, true
	case 'à': return 'a', 0x0300, true
	case 'á': return 'a', 0x0301, true
	case 'â': return 'a', 0x0302, true
	case 'ã': return 'a', 0x0303, true
	case 'ä': return 'a', 0x0308, true
	case 'å': return 'a', 0x030A, true
	case 'ç': return 'c', 0x0327, true
	case 'è': return 'e', 0x0300, true
	case 'é': return 'e', 0x0301, true
	case 'ê': return 'e', 0x0302, true
	case 'ë': return 'e', 0x0308, true
	case 'ì': return 'i', 0x0300, true
	case 'í': return 'i', 0x0301, true
	case 'î': return 'i', 0x0302, true
	case 'ï': return 'i', 0x0308, true
	case 'ñ': return 'n', 0x0303, true
	case 'ò': return 'o', 0x0300, true
	case 'ó': return 'o', 0x0301, true
	case 'ô': return 'o', 0x0302, true
	case 'õ': return 'o', 0x0303, true
	case 'ö': return 'o', 0x0308, true
	case 'ù': return 'u', 0x0300, true
	case 'ú': return 'u', 0x0301, true
	case 'û': return 'u', 0x0302, true
	case 'ü': return 'u', 0x0308, true
	case 'ý': return 'y', 0x0301, true
	case 'ÿ': return 'y', 0x0308, true
	}
	return 0, 0, false
}

is_ascii_upper :: proc(r: rune) -> bool { return r >= 'A' && r <= 'Z' }
is_ascii_lower :: proc(r: rune) -> bool { return r >= 'a' && r <= 'z' }
is_ascii_digit :: proc(r: rune) -> bool { return r >= '0' && r <= '9' }
is_ascii_alnum :: proc(r: rune) -> bool { return is_ascii_upper(r) || is_ascii_lower(r) || is_ascii_digit(r) }

cap_c :: proc(w: f64 = 14.375, h: f64 = CAP, spur: bool = false, overshoot: f64 = OVERSHOOT) -> [dynamic]Op {
	b, t := -overshoot, h + overshoot
	ry := 7.15
	rx := min(6.85, w * 0.5)
	ang := 24.0 * math.PI / 180.0
	cs, sn := math.cos(ang), math.sin(ang)
	right_center := w - rx * cs
	upper_center := right_center + (0.625 if spur else 0.0)
	sb := strings.builder_make(context.temp_allocator)
	emit_arc_s :: proc(sb: ^strings.Builder, x, y: f64, sweep: int, ex, ey: f64) {
		fmt.sbprintf(sb, "A%v %v 0 0 %d %v %v ", x, y, sweep, ex, ey)
	}
	emit_shoulder :: proc(sb: ^strings.Builder, rx, ry, cs, sn, b, t, right_center, upper_center: f64, inset: f64, upper, inward: bool) {
		x, y := rx - inset * STEM, ry - inset * BAR
		cy := t - ry if upper else b + ry
		cx := upper_center if upper else right_center
		sign := 1.0 if upper else -1.0
		tx, ty := cx + x * cs, cy + sign * y * sn
		ax, ay := cx, cy + sign * y
		sw := 1 if (upper == inward) else 0
		if inward { emit_arc_s(sb, x, y, sw, ax, ay) } else { emit_arc_s(sb, x, y, sw, tx, ty) }
	}
	fmt.sbprintf(&sb, "M%v %v ", upper_center + rx * cs, t - ry + ry * sn)
	emit_shoulder(&sb, rx, ry, cs, sn, b, t, right_center, upper_center, 0, true, true)
	fmt.sbprintf(&sb, "H%v ", rx)
	emit_arc_s(&sb, rx, ry, 1, 0, t - ry)
	fmt.sbprintf(&sb, "V%v ", b + ry)
	emit_arc_s(&sb, rx, ry, 1, rx, b)
	fmt.sbprintf(&sb, "H%v ", right_center)
	if spur {
		right := right_center + rx
		emit_arc_s(&sb, rx, ry, 1, right, b + ry)
		fmt.sbprintf(&sb, "V12.875 H7.25 V%v H%v V%v ", 12.875 - BAR, right - STEM, b + ry)
		emit_arc_s(&sb, rx - STEM, ry - BAR, 0, right_center, b + BAR)
	} else {
		emit_shoulder(&sb, rx, ry, cs, sn, b, t, right_center, upper_center, 0, false, false)
		fmt.sbprintf(&sb, "L%v %v ", right_center + (rx - STEM) * cs, b + ry - (ry - BAR) * sn)
		emit_shoulder(&sb, rx, ry, cs, sn, b, t, right_center, upper_center, 1, false, true)
	}
	fmt.sbprintf(&sb, "H%v ", rx)
	emit_arc_s(&sb, rx - STEM, ry - BAR, 0, STEM, b + ry)
	fmt.sbprintf(&sb, "V%v ", t - ry)
	emit_arc_s(&sb, rx - STEM, ry - BAR, 0, rx, t - BAR)
	fmt.sbprintf(&sb, "H%v ", upper_center)
	emit_shoulder(&sb, rx, ry, cs, sn, b, t, right_center, upper_center, 1, true, false)
	strings.write_string(&sb, "Z")
	return parse_path(strings.to_string(sb))
}

stem_bowl :: proc(top, bottom: f64, reverse: bool = false, hook: bool = false) -> [dynamic]Op {
	w := 13.75
	counter := oval_ops(STEM, BAR, w - STEM, X_HEIGHT - BAR, 3.82, 4.25, context.temp_allocator)
	if hook {
		outer := parse_path(
			"M11.05 18.625 H13.75 V-2.75 C13.75 -6.8 11 -9.375 6.9 -9.375 Q2.1 -9.375 .35 -5.85 " +
			"L2.95 -4.55 Q4.3 -6.505 6.9 -6.505 C9.25 -6.505 10.69 -5.15 10.69 -2.75 V2.25 Q8.8 0 6.35 0 " +
			"C2.85 0 0 3 0 6.95 V11.65 C0 15.5 2.8 18.625 6.5 18.625 Q9.25 18.625 10.95 16.25 Z",
			context.temp_allocator,
		)
		return ops_concat(outer[:], counter[:])
	}
	sh := fmt.tprintf("H%v V16.2", STEM) if top > X_HEIGHT else "H2.6 L2.7 16.25"
	tail := "Q4.5 0 2.8 2.25 L2.6 0 Z" if bottom == 0 else fmt.tprintf("Q4.7 0 %v 2.25 V%v Z", STEM, bottom)
	d := fmt.tprintf("M0 %v V%v %s Q4.4 %v 7.15 %v C10.95 %v %v 15.5 %v 11.65 V6.95 C%v 3.1 10.95 0 7.15 0 %s",
		bottom, top, sh, X_HEIGHT, X_HEIGHT, X_HEIGHT, w, w, w, tail)
	outer := parse_path(d, context.temp_allocator)
	ops := ops_concat(outer[:], counter[:])
	if reverse do return scale_move(ops[:], -1, 1, w)
	return ops
}

arch_ops :: proc(top: f64 = X_HEIGHT, double: bool = false) -> [dynamic]Op {
	sh := "H2.6 L2.7 16.25" if top == X_HEIGHT else fmt.tprintf("H%v V16.25", STEM)
	mid := ("Q10.7 18.625 12.1 16.0 Q14.15 18.625 16.7 18.625 C20.4 18.625 22.875 15.65 22.875 11.65 V0 " +
		"H19.815 V11.65 C19.815 13.95 18.3 15.755 16.45 15.755 C14.55 15.755 13 13.95 13 11.65 V0 " +
		"H9.94 V11.65 C9.94 13.95 8.5 15.755 6.55 15.755 ") if double else
		"C10.95 18.625 13.75 15.5 13.75 11.65 V0 H10.69 V11.65 C10.69 13.95 8.95 15.755 6.875 15.755 "
	return parse_path(fmt.tprintf("M0 0 V%v %s Q4.5 %v 7.2 %v %sC4.8 15.755 %v 13.95 %v 11.65 V0 Z",
		top, sh, X_HEIGHT, X_HEIGHT, mid, STEM, STEM))
}

ess_ops :: proc(lower: bool = false) -> [dynamic]Op {
	if lower {
		return parse_path(
			"M13.6 15.35 L11.1 14.1 Q9.9 16.2 7.95 16.2 H6.1 C4.3 16.2 3.15 15.1 3.15 13.65 " +
			"C3.15 11.9 4.55 11.5 7.15 10.95 C11.3 10.1 13.75 9.05 13.75 5.4 " +
			"C13.75 2.1 11.25 -.375 7.85 -.375 H5.9 Q1.9 -.375 0 3.35 L2.5 4.65 Q3.8 2.45 6 2.45 H7.85 " +
			"C9.6 2.45 10.72 3.7 10.72 5.25 C10.72 7.05 9.25 7.4 6.45 7.95 C2.5 8.75 .12 9.9 .12 13.45 " +
			"C.12 16.6 2.75 19 6.05 19 H7.9 Q11.8 19 13.6 15.35 Z")
	}
	return parse_path(
		"M14.45 22.65 L11.85 21.3 Q10.45 23.75 8.4 23.75 H7.0 C4.9 23.75 3.4 21.9 3.4 19.6 " +
		"C3.4 17.15 5.1 16.45 8.3 14.9 C12.45 12.95 14.875 11.1 14.875 6.9 " +
		"C14.875 2.85 12.0 -.375 8.1 -.375 H6.6 Q2.05 -.375 0 3.5 L2.65 4.95 Q4.05 2.5 6.5 2.5 H8.0 " +
		"C10.2 2.5 11.82 4.35 11.82 6.9 C11.82 9.55 10.0 10.7 6.95 12.1 C2.8 14.05 .35 15.7 .35 19.6 " +
		"C.35 23.55 3.25 26.625 7.1 26.625 H8.3 Q12.65 26.625 14.45 22.65 Z")
}

right_bowl :: proc(left, bottom, right, top, rx, ry: f64) -> [dynamic]Op {
	x := right - rx
	return parse_path(fmt.tprintf("M%v %v H%v A%v %v 0 0 1 %v %v V%v A%v %v 0 0 1 %v %v H%v Z",
		left, bottom, x, rx, ry, right, bottom + ry, top - ry, rx, ry, x, top, left))
}

six_ops :: proc(bowl_top: f64) -> [dynamic]Op {
	outline := parse_path(fmt.tprintf(
		"M14.45 22.7 L11.85 21.35 Q10.5 23.755 8.15 23.755 H6.85 C4.7 23.755 3.06 21.85 3.06 19.5 " +
		"V%v Q4.7 %v 6.9 %v H8.15 C12.05 %v 15 %v 15 %v V6.8 C15 2.85 12.05 -.375 8.15 -.375 " +
		"H6.85 C2.95 -.375 0 2.85 0 6.8 V19.5 C0 23.5 2.95 26.625 6.85 26.625 H8.15 Q12.5 26.625 14.45 22.7 Z",
		bowl_top - 1.95, bowl_top, bowl_top, bowl_top, bowl_top - 3.1, bowl_top - 7.1), context.temp_allocator)
	inner := oval_ops(STEM, 2.495, 15 - STEM, bowl_top - BAR, 3.8, 4.25, context.temp_allocator)
	return ops_concat(outline[:], inner[:])
}

shift_round_ends :: proc(ops: []Op, height, top_d, bot_d: f64) -> [dynamic]Op {
	out := make([dynamic]Op, len(ops))
	for op, i in ops {
		o := op
		for j in 0 ..< op.n {
			y := op.pts[j][1]
			if y >= height - BAR { y += top_d } else if y <= BAR { y += bot_d }
			o.pts[j] = {op.pts[j][0], y}
		}
		out[i] = o
	}
	return out
}

conduit_masters :: proc(conduit: bool = false) -> map[rune][dynamic]Op {
	g := make(map[rune][dynamic]Op, 128)
	overshoot := ROUND_OVERSHOOT if conduit else OVERSHOOT
	put :: proc(g: ^map[rune][dynamic]Op, r: rune, d: string) { g[r] = parse_path(d) }

	put(&g, 'A', "M0 0 L7.3 26.25 H9.85 L17 0 H13.81 L12.14 6.125 H4.90 L3.20 0 Z M5.70 9 H11.36 L8.56 19.28 Z")
	counter := right_bowl(STEM, 14.75, 14.875 - STEM, CAP - BAR, 3.7, 4.15)
	lobe := "M0 0 V26.25 H8.05 C11.9 26.25 14.875 23.1 14.875 19.25 V18.8 "
	waist := "C14.875 16.4 13.7 14.5 11.9 13.45 "
	lower_lobe := "C13.8 12.25 15 10.1 15 7.6 V6.9 C15 3.05 12.1 0 8.2 0 Z"
	b_out := parse_path(strings.concatenate({lobe, waist, lower_lobe}, context.temp_allocator), context.temp_allocator)
	b_low := right_bowl(STEM, BAR, 15 - STEM, 14.75 - BAR, 3.8, 4.0)
	g['B'] = ops_concat(b_out[:], counter[:], b_low[:])
	g['C'] = cap_c(overshoot = overshoot)
	d1 := right_bowl(0, 0, 15, CAP, 6.85, 7.15)
	d2 := right_bowl(STEM, BAR, 15 - STEM, CAP - BAR, 6.85 - STEM, 7.15 - BAR)
	g['D'] = ops_concat(d1[:], d2[:])
	put(&g, 'E', fmt.tprintf("M0 0 V%v H13.75 V%v H%v V14.75 H12 V%v H%v V%v H13.75 V0 Z", CAP, CAP - BAR, STEM, 14.75 - BAR, STEM, BAR))
	put(&g, 'F', fmt.tprintf("M0 0 V%v H13.75 V%v H%v V14.75 H12 V%v H%v V0 Z", CAP, CAP - BAR, STEM, 14.75 - BAR, STEM))
	g['G'] = cap_c(spur = true, overshoot = overshoot)
	put(&g, 'H', fmt.tprintf("M0 0 V%v H%v V14.75 H%v V%v H15.5 V0 H%v V%v H%v V0 Z", CAP, STEM, 15.5 - STEM, CAP, 15.5 - STEM, 14.75 - BAR, STEM))
	g['I'] = box_ops(0, 0, STEM, CAP)
	put(&g, 'J', "M10.065 26.25 H13.125 V6.75 C13.125 2.75 10.15 -.375 6.4 -.375 Q2 -.375 0 3.5 L2.6 4.9 Q4 2.495 6.4 2.495 C8.45 2.495 10.065 4.35 10.065 6.75 Z")
	put(&g, 'K', "M0 0 V26.25 H3.06 V13.45 L12.4 26.25 H16 L8.15 15.65 L16.875 0 H13.25 L6.15 12.8 L3.06 8.8 V0 Z")
	put(&g, 'L', fmt.tprintf("M0 0 V%v H%v V%v H13.75 V0 Z", CAP, STEM, BAR))
	put(&g, 'M', "M0 0 V26.25 H2.95 L9.55 9.1 L16.2 26.25 H19.125 V0 H16.06 V19 L10.45 3.875 H8.75 L3.06 19 V0 Z")
	put(&g, 'N', "M0 0 V26.25 H2.85 L12.44 6.85 V26.25 H15.5 V0 H12.7 L3.06 19.25 V0 Z")
	g['O'] = ring_ops(15, CAP, overshoot = overshoot)
	p_out := parse_path(fmt.tprintf("%sC14.875 15.0 11.9 11.875 8.05 11.875 H%v V0 Z", lobe, STEM), context.temp_allocator)
	g['P'] = ops_concat(p_out[:], counter[:])
	g['Q'] = union_ops(g['O'][:], box_ops(6.15, -3.875, 8.85, 5.25, context.temp_allocator)[:])
	r_out := parse_path(fmt.tprintf("%sC14.875 15.75 13.25 13.55 11.1 12.4 L15.125 0 H11.9 L8 11.875 H%v V0 Z", lobe, STEM), context.temp_allocator)
	g['R'] = ops_concat(r_out[:], counter[:])
	g['S'] = ess_ops()
	g['T'] = parse_path(fmt.tprintf("M0 %v H13.875 V%v H%v V0 h%v V%v H0 Z", CAP, CAP - BAR, (13.875 + STEM) * 0.5, -STEM, CAP - BAR))
	put(&g, 'U', "M0 26.25 H3.06 V6.8 A3.8 4.3 0 0 1 6.86 2.5 H8.14 A3.8 4.3 0 0 1 11.94 6.8 V26.25 H15 V6.8 A6.86 7.175 0 0 0 8.14 -.375 H6.86 A6.86 7.175 0 0 0 0 6.8 Z")
	put(&g, 'V', "M0 26.25 H3.25 L8.5 5.85 L13.875 26.25 H17 L9.8 0 H7.2 Z")
	put(&g, 'W', "M0 26.25 H3.35 L6.9 5.7 L11.8 26.25 H13.45 L18.55 5.7 L21.9 26.25 H25.125 L20.0 0 H17.3 L12.6 18.35 L7.85 0 H5.2 Z")
	put(&g, 'X', "M0 26.25 H3.65 L8.15 16.2 L12.75 26.25 H16.25 L10.05 13.125 L16.25 0 H12.6 L8.1 10 L3.5 0 H0 L6.2 13.125 Z")
	put(&g, 'Y', "M0 26.25 H3.65 L8.375 15.7 L13.35 26.25 H16.75 L9.905 12 V0 H6.845 V12 Z")
	put(&g, 'Z', fmt.tprintf("M.45 %v H14.05 V25.5 L4.5 %v H14.25 V0 H0 V1.35 L9.75 %v H.45 Z", CAP, BAR, CAP - BAR))

	put(&g, 'a', "M.15 15.25 Q2.1 19 6.5 19 C10.5 19 13.375 15.95 13.375 12.05 V0 H10.75 L10.6 2.1 Q8.8 0 6.55 0 H5.2 C2.25 0 0 2.2 0 5.1 C0 8.05 2.35 10.25 5.4 10.25 H10.315 V12.05 C10.315 14.35 8.65 16.13 6.5 16.13 Q4.1 16.13 2.7 13.8 Z M10.315 7.875 H5.45 C4.1 7.875 3.06 6.65 3.06 5.35 C3.06 3.95 4.1 2.87 5.45 2.87 H6.85 Q9.05 2.87 10.315 5.8 Z")
	g['b'] = stem_bowl(CAP, 0)
	g['c'] = cap_c(13.125, X_HEIGHT, overshoot = overshoot)
	g['d'] = stem_bowl(CAP, 0, true)
	put(&g, 'e', "M3.06 8.875 V6.8 C3.06 4.45 4.7 2.5 6.9 2.5 Q9.35 2.5 10.65 5 L13.25 3.55 Q11.35 -.375 6.9 -.375 C3.1 -.375 0 2.85 0 6.8 V11.85 C0 15.85 3.0 19 6.9 19 C10.75 19 13.75 15.85 13.75 11.85 V8.875 Z M3.06 11.375 H10.69 V11.85 C10.69 14.15 9 16.13 6.9 16.13 C4.75 16.13 3.06 14.15 3.06 11.85 Z")
	put(&g, 'f', "M1.75 0 V13.75 H0 V16.625 H1.75 V19.55 C1.75 23.6 4.65 26.625 8.65 26.625 Q9.85 26.625 10.5 26.4 L9.75 23.7 H8.65 C6.5 23.7 4.81 21.85 4.81 19.55 V16.625 H8.45 V13.75 H4.81 V0 Z")
	g['g'] = stem_bowl(X_HEIGHT, DESCENDER, hook = true)
	g['h'] = arch_ops(CAP)
	g['i'] = box_ops(0, 0, STEM, X_HEIGHT)
	g['j'] = parse_path("M3.625 18.625 H6.685 V-2.75 C6.685 -6.6 3.8 -9.4 0 -9.75 V-6.875 C2.2 -6.65 3.625 -4.8 3.625 -2.75 Z")
	put(&g, 'k', "M0 0 V26.25 H3.06 V11.4 L9.65 18.625 H13.3 L7.6 12.15 L14.25 0 H10.6 L5.55 9.55 L3.06 6.65 V0 Z")
	g['l'] = box_ops(0, 0, STEM, CAP)
	g['m'] = arch_ops(double = true)
	g['n'] = arch_ops()
	g['o'] = ring_ops(13.75, X_HEIGHT, overshoot = overshoot)
	g['p'] = stem_bowl(X_HEIGHT, DESCENDER)
	g['q'] = stem_bowl(X_HEIGHT, DESCENDER, true)
	put(&g, 'r', "M0 0 V18.625 H2.6 L2.7 16.25 Q4.45 18.625 7.05 18.625 Q7.65 18.625 8 18.45 V15.35 Q7.6 15.55 6.9 15.55 C4.85 15.55 3.06 13.9 3.06 11.65 V0 Z")
	g['s'] = ess_ops(true)
	put(&g, 't', "M0 15.755 V17.7 L4.45 22.5 H6 V18.625 H9.5 V15.755 H6 V6.65 C6 4.45 7.3 2.8 9.5 2.48 V-.375 C5.6 -.2 2.94 2.65 2.94 6.65 V15.755 Z")
	g['u'] = scale_move(arch_ops()[:], -1, -1, 13.75, X_HEIGHT)
	put(&g, 'v', "M0 18.625 H3.25 L8.125 4.875 L13 18.625 H16.25 L9.4 0 H6.85 Z")
	put(&g, 'w', "M0 18.625 H3.3 L6.55 4.8 L9.95 18.625 H12.8 L16.2 4.8 L19.5 18.625 H22.625 L17.55 0 H14.9 L11.35 14.05 L7.75 0 H5.1 Z")
	put(&g, 'x', "M0 18.625 H3.5 L7.35 11.85 L11.35 18.625 H14.625 L9.25 9.3 L14.625 0 H11.1 L7.25 6.85 L3.3 0 H0 L5.45 9.3 Z")
	put(&g, 'y', "M0 18.625 H3.06 V7 C3.06 4.65 4.8 2.87 6.875 2.87 C8.95 2.87 10.69 4.65 10.69 7 V18.625 H13.75 V-2.75 C13.75 -6.75 10.85 -9.75 6.9 -9.75 Q2.7 -9.75 .65 -6.0 L3.25 -4.65 Q4.65 -6.875 6.9 -6.875 C9.1 -6.875 10.69 -5 10.69 -2.75 V2.25 Q9.1 0 6.45 0 C2.7 0 0 3.15 0 7 Z")
	put(&g, 'z', "M.125 18.5 H13.375 V17.55 L4.5 2.875 H13.875 V0 H0 V1.15 L8.95 15.625 H.125 Z")

	g['0'] = ring_ops(15.125, CAP, overshoot = overshoot)
	put(&g, '1', "M0 19.7 L6.55 26.25 H8 V2.875 H12.75 V0 H.125 V2.875 H4.94 V20.8 L1.85 17.65 Z")
	put(&g, '2', "M0 22.75 Q1.95 26.625 6.5 26.625 H7.8 C11.65 26.625 14.625 23.4 14.625 19.55 C14.625 15.25 12.25 13.1 8.1 10.45 C4.9 8.35 3.55 6.8 3.55 4 V2.87 H14.25 V0 H.5 V4 C.5 8.1 2.25 10.45 6.4 13.25 C9.85 15.55 11.565 17.0 11.565 19.55 C11.565 21.9 9.9 23.755 7.8 23.755 H6.65 Q4.05 23.755 2.6 21.35 Z")
	put(&g, '3', "M0 22.75 Q1.95 26.625 6.4 26.625 H7.55 C11.35 26.625 14.25 23.6 14.25 19.75 V19.15 Q14.25 15.65 11.25 13.55 Q14.375 11.55 14.375 8.1 V6.8 C14.375 2.7 11.45 -.375 7.55 -.375 H6.4 Q1.95 -.375 0 3.55 L2.6 4.9 Q4.0 2.495 6.4 2.495 H7.55 C9.7 2.495 11.315 4.4 11.315 6.8 V7.85 C11.315 10.25 9.7 12.125 7.55 12.125 H4.0 V15 H7.55 C9.7 15 11.315 16.875 11.315 19.15 V19.55 C11.315 21.9 9.7 23.755 7.55 23.755 H6.4 Q4 23.755 2.6 21.35 Z")
	put(&g, '4', "M0 9 L10.35 26.25 H13.75 V9 H17.25 V6.125 H13.75 V0 H10.69 V6.125 H0 Z M3.0 9 H10.69 V22.35 Z")
	put(&g, '5', "M1 26.25 H14 V23.38 H4.06 V15 H7.55 C11.45 15 14.375 11.9 14.375 8 V6.8 C14.375 2.85 11.45 -.375 7.55 -.375 H6.65 Q2.05 -.375 0 3.55 L2.65 4.95 Q4.0 2.495 6.65 2.495 H7.55 C9.75 2.495 11.315 4.4 11.315 6.8 V8 C11.315 10.3 9.7 12.13 7.55 12.13 H1 Z")
	g['6'] = six_ops(15.25)
	put(&g, '7', "M0 26.25 H13.75 V21.55 C13.75 17.4 12.05 15.1 8.05 12.15 C5.1 9.95 3.875 8.55 3.875 5.65 V0 H.815 V5.65 C.815 9.85 2.4 12.1 6.35 14.95 C9.65 17.4 10.69 18.8 10.69 21.55 V23.38 H0 Z")
	e8_out := parse_path(
		"M0 19.6 C0 23.55 2.95 26.625 6.85 26.625 H8.2 C12.15 26.625 15.125 23.55 15.125 19.6 V19.15 " +
		"Q15.125 15.65 11.95 13.35 Q15.125 11.4 15.125 7.5 V6.8 C15.125 2.85 12.15 -.375 8.2 -.375 " +
		"H6.85 C2.95 -.375 0 2.85 0 6.8 V7.5 Q0 11.4 3.15 13.35 Q0 15.65 0 19.15 Z", context.temp_allocator)
	e8_t := oval_ops(STEM, 14.75, 15.125 - STEM, 23.755, 3.8, 4.15, context.temp_allocator)
	e8_b := oval_ops(STEM, 2.495, 15.125 - STEM, 11.88, 3.8, 4.25, context.temp_allocator)
	g['8'] = ops_concat(e8_out[:], e8_t[:], e8_b[:])
	g['9'] = scale_move(six_ops(16.625)[:], -1, -1, 15, CAP)

	if conduit {
		extra := overshoot - OVERSHOOT
		ShiftSpec :: struct { chars: string, h, t, b: f64 }
		specs := [6]ShiftSpec{
			{"S3689", CAP, extra, -extra},
			{"es", X_HEIGHT, extra, -extra},
			{"2f", CAP, extra, 0},
			{"JU5", CAP, 0, -extra},
			{"a", X_HEIGHT, (8.0 / 15.0) / INK_SCALE_Y - OVERSHOOT, 0},
			{"t", X_HEIGHT, 0, OVERSHOOT},
		}
		for sp in specs {
			for r in sp.chars {
				g[r] = shift_round_ends(g[r][:], sp.h, sp.t, sp.b)
			}
		}
	}
	return g
}

accent_ops :: proc(mark: rune, cx: f64, capital: bool) -> [dynamic]Op {
	low := 28.625 if capital else 20.875
	switch mark {
	case 0x0300, 0x0301:
		w := 7.1 if capital else 6.75
		h := 4.625 if capital else 5.5
		left := cx - w * 0.5 - 1.9
		grave := parse_path(fmt.tprintf("M%v %v h3.4 l%v %v h-1.9 Z", left, low + h, w - 3.4, -h))
		if mark == 0x0300 do return grave
		return scale_move(grave[:], -1, 1, 2 * cx)
	case 0x0302:
		hat := parse_path("M0 0 L3.5 5.5 H5.3 L8.8 0 H6.7 L4.4 3.35 L2.1 0 Z", context.temp_allocator)
		w := 8.375 if capital else 8.875
		h := 4.875 if capital else 5.625
		return scale_move(hat[:], w / 8.8, h / 5.5, cx - w * 0.5, low)
	case 0x0303:
		wave := parse_path("M0 1 Q1.1 4.5 3.7 4.5 C6.1 4.5 7.5 2.1 9 2.1 Q10.4 2.1 11.2 4.1 L11.2 2.6 Q10 0 8.4 0 C6 0 4.4 2.5 2.9 2.5 Q1.5 2.5 .8 .4 Z", context.temp_allocator)
		w := 10.125 if capital else 11.25
		h := 3.875 if capital else 4.625
		return scale_move(wave[:], w / 11.2, h / 4.5, cx - w * 0.5, low + 0.25)
	case 0x030A:
		y := 28.6 if capital else 24.875
		return ops_concat(oval_ops(cx - 3.3, y - 4, cx + 3.3, y + 4, -1, -1, context.temp_allocator)[:],
			oval_ops(cx - 1.7, y - 2.4, cx + 1.7, y + 2.4, -1, -1, context.temp_allocator)[:])
	case 0x0308:
		cy := 30.85 if capital else 23.48
		hd := 2.9 if capital else 3.07
		rad := 1.82 if capital else 1.91
		cs := [2]Contour{circle_contour(cx - hd, cy, rad, context.temp_allocator), circle_contour(cx + hd, cy, rad, context.temp_allocator)}
		return ops_from_contours(cs[:])
	}
	return nil
}

add_symbols :: proc(g: ^map[rune][dynamic]Op) {
	put :: proc(g: ^map[rune][dynamic]Op, r: rune, d: string) { g[r] = parse_path(d) }
	dot := oval_ops(0, -0.3, 4.55, 4.25)
	quote := parse_path("M0 27 H3.5 L2.65 20.5 H1.1 Z")
	ex := parse_path("M.65 27 H4.05 V16 L3.15 8.4 H1.55 L.65 16 Z", context.temp_allocator)
	g['!'] = ops_concat(ex[:], dot[:])
	g['"'] = ops_concat(quote[:], scale_move(quote[:], x = 6, allocator = context.temp_allocator)[:])
	hash_stem := parse_path("M0 0 L7.2 27 H9.65 L2.5 0 Z", context.temp_allocator)
	lean_bar :: proc(l, b, w: f64) -> [dynamic]Op {
		return parse_path(fmt.tprintf("M%v %v L%v %v H%v L%v %v Z", l, b, l + 0.65, b + 2.7, l + w + 0.65, l + w, b), context.temp_allocator)
	}
	h_stems := ops_concat(hash_stem[:], scale_move(hash_stem[:], x = 8.3, allocator = context.temp_allocator)[:], allocator = context.temp_allocator)
	g['#'] = union_ops(union_ops(h_stems[:], lean_bar(0.2, 8.6, 18.3)[:], context.temp_allocator)[:], lean_bar(2, 16.6, 18.3)[:])
	g['$'] = union_ops(g['S'][:], box_ops(7.05, -2.7, 9.1, 29.9, context.temp_allocator)[:])
	pr := ring_ops(8, 11, 2.1, 2.1, allocator = context.temp_allocator)
	g['%'] = ops_concat(scale_move(pr[:], y = 16.5, allocator = context.temp_allocator)[:],
		scale_move(pr[:], x = 10.6, y = 0.3, allocator = context.temp_allocator)[:],
		parse_path("M2.75 0 L14.9 27 H17 L4.8 0 Z", context.temp_allocator)[:])
	put(g, '&', "M22.9 0 Q19.6 .1 16.6 3.7 Q13.8 -.4 8.3 -.4 Q0 -.4 0 7 Q0 11.5 5.4 14.4 Q1.4 18.1 1.4 21.2 Q1.4 27.45 8.9 27.45 Q16.5 27.45 16.5 20.9 Q16.5 16.5 10 13.8 L16.1 8 Q17.75 14.7 23.6 15.2 V12.1 Q19.7 11.7 18.4 5.8 Q21.3 2.6 23.9 2.4 Z M7.5 16.1 Q13.4 18.5 13.4 21.2 Q13.4 24.8 8.9 24.8 Q4.6 24.8 4.6 21.2 Q4.6 18.5 7.5 16.1 Z M7.6 12.5 Q3.2 10.4 3.2 7.15 Q3.2 2.35 8.5 2.35 Q12.5 2.35 14.6 5.6 Z")
	g['\''] = quote
	put(g, '(', "M7.3 32 V29.2 Q3.1 27.9 3.1 24 V.6 Q3.1 -3.2 7.3 -4.5 V-7.4 Q0 -5.9 0 .5 V24 Q0 30.7 7.3 32 Z")
	g[')'] = scale_move(g['('][:], -1, 1, 7.3)
	put(g, '*', "M6.4 30 H9 L8.4 24.2 L13.15 27.7 L14.65 25.2 L9.35 22.9 L14.65 20.55 L13.15 18.1 L8.4 21.5 L9 15.8 H6.4 L6.95 21.5 L2.3 18.1 L.75 20.55 L6.05 22.9 L.75 25.2 L2.3 27.7 L6.95 24.2 Z")
	put(g, '+', "M0 9.25 H7.9 V1.4 H10.1 V9.25 H18 V11.55 H10.1 V19.5 H7.9 V11.55 H0 Z")
	put(g, ',', "M.4 4.25 H4.7 V.4 Q4.7 -2.8 1.2 -5.5 L0 -4.5 Q2.05 -2.1 2.05 .6 H.4 Z")
	g['-'] = box_ops(0, 8, 7, 11)
	g['.'] = dot
	put(g, '/', "M0 0 L12.6 27 H15 L2.4 0 Z")
	g[':'] = ops_concat(dot[:], scale_move(dot[:], y = 12, allocator = context.temp_allocator)[:])
	g[';'] = ops_concat(g[','][:], scale_move(dot[:], y = 12, allocator = context.temp_allocator)[:])
	put(g, '<', "M15.05 20 L15.8 17.7 L3.6 10.8 L15.8 3.9 L15 1.65 L0 9.5 V12 Z")
	g['>'] = scale_move(g['<'][:], -1, 1, 15.8)
	g['='] = ops_concat(box_ops(0, 5.5, 18, 7.8, context.temp_allocator)[:], box_ops(0, 13.5, 18, 15.8, context.temp_allocator)[:])
	q_top := parse_path("M0 23.5 Q2 27.5 7.9 27.5 Q16.1 27.5 16.1 20.6 Q16.1 17 10.9 14.2 Q7.95 12.5 7.95 10.7 V8.65 H4.8 V10.8 Q4.8 14.2 9.6 17 Q12.9 19 12.9 21 Q12.9 24.8 7.9 24.8 Q4.5 24.8 2.65 22.3 Z", context.temp_allocator)
	g['?'] = ops_concat(q_top[:], scale_move(dot[:], x = 4.05, allocator = context.temp_allocator)[:])
	at_o := parse_path("M21.8 0 H6.2 Q0 0 0 6 V21 Q0 27 6.1 27 H18 Q24.15 27 24.15 21 V12.2 Q24.15 7.35 19.3 7.35 Q16.9 7.35 15.4 9 Q13.85 7.35 11.1 7.35 Q6.4 7.35 6.4 12.4 V15.9 Q6.4 20.95 11.2 20.95 Q13.8 20.95 15.15 19.4 V20.65 H17.7 V12 Q17.7 9.65 19.4 9.65 Q21.55 9.65 21.55 12.2 V21 Q21.55 24.65 18 24.65 H6.1 Q2.55 24.65 2.55 21 V6 Q2.55 2.4 6.2 2.4 H21.8 Z", context.temp_allocator)
	g['@'] = ops_concat(at_o[:], oval_ops(9, 9.65, 15.15, 18.65, 3, 3, context.temp_allocator)[:])
	put(g, '[', "M0 -7 V31.6 H7.45 V28.85 H3.15 V-4.4 H7.45 V-7 Z")
	g['\\'] = scale_move(g['/'][:], -1, 1, 15)
	g[']'] = scale_move(g['['][:], -1, 1, 7.45)
	put(g, '^', "M0 13.5 L8 28 H10 L18 13.5 H15.4 L9 25 L2.6 13.5 Z")
	g['_'] = box_ops(0, -9.4, 10.4, -7)
	put(g, '`', "M0 27 H4.3 L7.5 21.2 H5.2 Z")
	put(g, '{', "M11.7 32 V29.25 Q7.35 28.15 7.35 23.7 V17.15 Q7.35 13.8 3.85 12.3 Q7.35 10.85 7.35 7.35 V1 Q7.35 -3.45 11.7 -4.65 V-7.35 Q4.2 -5.95 4.2 .85 V7.3 Q4.2 10.55 .2 10.95 V13.6 Q4.2 14.05 4.2 17.3 V23.85 Q4.2 30.65 11.7 32 Z")
	g['}'] = scale_move(g['{'][:], -1, 1, 11.7)
	g['|'] = box_ops(0, -10.1, 2.35, 32.5)
	put(g, '~', "M0 9.6 Q1.6 13.1 5.2 13.1 C8.65 13.1 11.1 10.7 13.55 10.7 Q16.1 10.7 17.3 13.1 L18 11.2 Q16.6 7.8 13.3 7.8 C9.65 7.8 7.45 10.25 4.9 10.25 Q2.65 10.25 .95 7.9 Z")
	g['¡'] = scale_move(g['!'][:], -1, -1, 4.65, 19.5)
	g['¢'] = union_ops(scale_move(g['c'][:], y = 1.2, allocator = context.temp_allocator)[:], box_ops(6.3, -3.4, 8.5, 24.2, context.temp_allocator)[:])
	put(g, '£', "M.1 0 V2.8 H2 Q5.85 3 5.85 7.2 V12.4 H3.7 V15.1 H5.85 V20.3 Q5.85 27.45 13.1 27.45 Q18.5 27.45 20.4 23.45 L17.8 22.3 Q16.65 24.85 13.1 24.85 Q9.1 24.85 9.1 20.3 V15.1 H13.25 V12.4 H9.1 V7.2 Q9.1 4.35 7.5 2.8 H20.75 V0 Z")
	cur := ops_concat(oval_ops(2, 8, 17.8, 23.8, -1, -1, context.temp_allocator)[:], oval_ops(4.4, 10.4, 15.4, 21.4, -1, -1, context.temp_allocator)[:])
	arm := parse_path("M0 8.1 L4.45 12.6 L6 11 L1.6 6.55 Z", context.temp_allocator)
	for tr in ([4][4]f64{{1, 1, 0, 0}, {-1, 1, 19.8, 0}, {1, -1, 0, 31.8}, {-1, -1, 19.8, 31.8}}) {
		cur = union_ops(cur[:], scale_move(arm[:], tr[0], tr[1], tr[2], tr[3], context.temp_allocator)[:])
	}
	g['¤'] = cur
	g['¥'] = union_ops(union_ops(g['Y'][:], box_ops(0, 4.65, 18.7, 7.1, context.temp_allocator)[:], context.temp_allocator)[:], box_ops(0, 11.8, 18.7, 14.3, context.temp_allocator)[:])
	g['¦'] = ops_concat(box_ops(0, -10, 2.35, 7.3, context.temp_allocator)[:], box_ops(0, 15.2, 2.35, 32.5, context.temp_allocator)[:])
	put(g, '§', "M16.5 23.4 L13.85 22.2 Q12.4 24.8 8.4 24.8 Q3.35 24.8 3.35 20.55 C3.35 17.7 5.3 16.35 9.65 14.4 C14.65 12.1 17 10.2 17 6.35 Q17 3.65 14.7 1.65 Q17 -.3 17 -2.65 Q17 -9.45 8.5 -9.45 Q2.45 -9.45 .3 -5.55 L3 -4.3 Q4.45 -6.8 8.5 -6.8 Q13.75 -6.8 13.75 -2.75 C13.75 -.25 11.65 1.5 7.25 3.5 C2.6 5.55 0 7.6 0 11.1 Q0 14 2.5 16 Q0 18.2 0 20.65 Q0 27.5 8.4 27.5 Q14.4 27.5 16.5 23.4 Z M5 14.1 Q3.2 13.1 3.2 11 C3.2 8.55 6.1 7.05 9.85 5.35 L12.4 3.9 Q13.8 5 13.8 6.45 C13.8 9 11.35 10.55 7.4 12.4 Z")
	g['¨'] = accent_ops(0x0308, 9.6875, false)
	g['©'] = ops_concat(oval_ops(0, -2.55, 24.1, 24.4, 6.5, 6.1, context.temp_allocator)[:],
		oval_ops(2.45, -0.2, 21.65, 22.05, 4.45, 3.85, context.temp_allocator)[:],
		scale_move(g['c'][:], 0.72, 0.72, 6.7, 4.2, context.temp_allocator)[:])
	g['ª'] = scale_move(g['a'][:], 0.69, 0.69, 0, 14)
	chev := parse_path("M8.5 19.7 L9.1 17.15 L3.25 12.45 L9.1 7.3 L8.5 4.9 L0 11.4 V13.55 Z", context.temp_allocator)
	g['«'] = ops_concat(chev[:], scale_move(chev[:], x = 9.8, allocator = context.temp_allocator)[:])
	put(g, '¬', "M0 16 H18 V6.65 H15.75 V13.7 H0 Z")
	g[0x00AD] = box_ops(0, 9, 18, 11.6)
	g['®'] = ops_concat(oval_ops(0, 12.15, 15.75, 27.4, -1, -1, context.temp_allocator)[:],
		oval_ops(1.45, 13.6, 14.3, 26, -1, -1, context.temp_allocator)[:],
		scale_move(g['R'][:], 0.37, 0.33, 4.8, 15.4, context.temp_allocator)[:])
	g['¯'] = box_ops(0, 23.5, 9.6, 26.1)
	g['°'] = ring_ops(8.7, 10.65, 2.05, 2.05)
	g['±'] = ops_concat(scale_move(g['+'][:], y = 3.65, allocator = context.temp_allocator)[:], box_ops(0, 0, 18, 2.2, context.temp_allocator)[:])
	g['²'] = scale_move(g['2'][:], 0.66, 0.56, 0, 11)
	g['³'] = scale_move(g['3'][:], 0.66, 0.56, 0, 11)
	g['¹'] = scale_move(g['1'][:], 0.66, 0.56, 0, 11)
	g['´'] = scale_move(g['`'][:], -1, 1, 7.5)
	put(g, 'µ', "M0 -6.5 V19 H3.05 V6.8 Q3.05 2.5 7.6 2.5 Q12.25 2.5 12.25 7 V19 H15.35 V0 H12.7 L12.4 2.65 Q10.5 0 6.9 0 Q4.6 0 3.05 1.45 V-6.5 Z")
	put(g, '¶', "M10.15 -9.3 V5.45 H8.45 Q0 5.45 0 12.9 V19.8 Q0 27 8.45 27 H21.55 V-9.3 H18.35 V24.4 H13.35 V-9.3 Z")
	g['·'] = scale_move(dot[:], y = 8.3)
	put(g, '¸', "M3.3 1 H5.55 L4.1 -2.75 Q6.85 -3.5 6.85 -5.95 Q6.85 -9.55 .65 -9.6 V-7.75 Q4.6 -7.75 4.6 -5.95 Q4.6 -4.55 2.05 -3.8 Z")
	g['º'] = scale_move(g['o'][:], 0.74, 0.69, 0, 14)
	g['»'] = scale_move(g['«'][:], -1, 1, 18.9)
	fracslash := parse_path("M8.75 0 L20.1 27 H22.2 L10.85 0 Z", context.temp_allocator)
	for fr in ([3][3]rune{{'¼', '1', '4'}, {'½', '1', '2'}, {'¾', '3', '4'}}) {
		num := scale_move(g[fr[1]][:], 0.67, 0.55, 0, 10.1, context.temp_allocator) if fr[1] == '1' else scale_move(g[fr[1]][:], 0.69, 0.68, 0, 9.1, context.temp_allocator)
		den := scale_move(g[fr[2]][:], 0.65, 0.68, 17, -4.5, context.temp_allocator) if fr[2] == '4' else scale_move(g[fr[2]][:], 0.68, 0.52, 18.4, 0, context.temp_allocator)
		g[fr[0]] = ops_concat(num[:], fracslash[:], den[:])
	}
	g['¿'] = scale_move(g['?'][:], -1, -1, 16.1, 19.5)
	put(g, 'Æ', "M0 0 L15.6 27 H30.8 V24.3 H18.8 V15.15 H28.65 V12.45 H18.8 V2.75 H30.8 V0 H15.5 V6.8 H7.5 L3.6 0 Z M9.05 9.5 H15.5 V21.5 Z")
	g['Ð'] = union_ops(g['D'][:], box_ops(-2.5, 12.35, 7.3, 15.15, context.temp_allocator)[:])
	put(g, '×', "M0 16.5 L1.75 18.3 L7.9 11.8 L14 18.3 L15.75 16.5 L9.5 10.15 L15.75 3.8 L14 2.15 L7.9 8.45 L1.75 2.15 L0 3.8 L6.2 10.15 Z")
	g['Ø'] = union_ops(g['O'][:], parse_path("M2.6 3.75 L13.6 24.7 L15.3 23.55 L4.2 2.8 Z", context.temp_allocator)[:])
	put(g, 'Þ', "M0 0 V27 H3.4 V22 H9.6 Q17 22 17 15.4 V14.4 Q17 7.8 9.6 7.8 H3.4 V0 Z M3.4 10.5 H9.6 Q13.7 10.5 13.7 14.4 V15.4 Q13.7 19.3 9.6 19.3 H3.4 Z")
	put(g, 'ß', "M2.5 0 V14.5 H0 V17.15 H2.5 V20.5 Q2.5 27.5 10 27.5 Q17.7 27.5 17.7 20.6 V19.2 Q17.7 16.1 13.55 14.1 Q17.9 12 17.9 8.75 V6.7 Q17.9 1 11.5 -.5 V2.35 Q14.7 3.7 14.7 6.8 V8.8 Q14.7 11.65 11.2 12.7 V15.55 Q14.5 16.65 14.5 19.2 V20.6 Q14.5 24.85 10 24.85 Q5.55 24.85 5.55 20.55 V0 Z")
	put(g, 'æ', "M.5 15.8 Q2.5 19.45 7.4 19.45 Q11.6 19.45 14.1 16.8 Q16.4 19.45 20.3 19.45 Q27.8 19.45 27.8 12.6 V9.1 H15.2 V6.6 Q15.2 2.4 20.2 2.4 Q23.5 2.4 25.1 4.75 L27.7 3.5 Q25.4 -.45 20.2 -.45 Q15.8 -.45 13.5 2.7 Q11 -.45 6.7 -.45 Q0 -.45 0 5.5 Q0 10.65 6.5 10.65 H12.1 V12.65 Q12.1 16.8 7.4 16.8 Q4.4 16.8 3 14.55 Z M15.2 11.7 H24.7 V12.7 Q24.7 16.8 20.2 16.8 Q15.2 16.8 15.2 12.7 Z M12.1 8.1 H6.6 Q3.1 8.1 3.1 5.55 Q3.1 2.35 6.9 2.35 Q12.1 2.35 12.1 7 Z")
	eth_o := parse_path("M13.6 20 Q15.45 17 15.45 12.7 V6.8 Q15.45 -.45 7.8 -.45 Q0 -.45 0 6.8 V12.7 Q0 19.4 7.2 19.4 Q8.1 19.4 9.1 19.15 L6.5 22.1 L.95 19.85 L0 21.4 L5.25 23.8 L.3 27 H4 L7.95 24.75 L11.6 26.45 L12.6 24.9 L9.25 23.1 Z", context.temp_allocator)
	g['ð'] = ops_concat(eth_o[:], oval_ops(3, 2.35, 12.4, 16.8, 4.65, 4.4, context.temp_allocator)[:])
	g['÷'] = ops_concat(box_ops(0, 9.15, 18, 11.5, context.temp_allocator)[:],
		oval_ops(6.9, 1.45, 11.1, 5.65, -1, -1, context.temp_allocator)[:],
		oval_ops(6.9, 15.15, 11.1, 19.35, -1, -1, context.temp_allocator)[:])
	g['ø'] = union_ops(g['o'][:], parse_path("M2.1 3.4 L11.7 17.2 L13.3 16.3 L3.8 2.4 Z", context.temp_allocator)[:])
	g['þ'] = stem_bowl(CAP, DESCENDER)
}

bearing_for :: proc(r: rune) -> (f64, bool) {
	switch r {
	case 'j': return -1, true
	case 'Y': return -0.25, true
	case 'J': return 0, true
	case 't', 'v': return 0.125, true
	case 'T': return 0.25, true
	case 'A', 'V', 'w': return 0.375, true
	case 'W': return 0.5, true
	case 'X', 'Z', 'x': return 0.875, true
	case 'z': return 1, true
	case 'f': return 1.375, true
	case 's', '4': return 1.5, true
	case 'a': return 1.625, true
	case 'S': return 1.75, true
	case 'c', 'd', 'e', 'g', 'o', 'q', '9': return 2, true
	case '0', '8': return 2.25, true
	case 'C', 'G', 'O', 'Q', 'u', 'y', '3': return 2.375, true
	case '2': return 2.5, true
	case 'b', 'h', 'i', 'k', 'l', 'm', 'n', 'p', 'r', '6': return 2.625, true
	case 'U', '5': return 2.75, true
	case 'B', 'D', 'E', 'F', 'H', 'I', 'K', 'L', 'M', 'N', 'P', 'R': return 3, true
	case '7': return 3.25, true
	case '1': return 3.875, true
	}
	return 0, false
}

symbol_box_for :: proc(r: rune) -> ([4]f64, bool) {
	switch r {
	case '!': return {3.625, -0.5, 7.625, 26.25}, true
	case '"': return {1.5, 19, 9.75, 26.25}, true
	case '#': return {1.375, 0, 20.125, 26.25}, true
	case '$': return {2.25, -2.5, 17, 28.75}, true
	case '%': return {1.75, 0, 17.5, 26.25}, true
	case '&': return {2.25, -0.375, 23.25, 26.625}, true
	case '\'': return {1.5, 19, 4.625, 26.25}, true
	case '(': return {4.375, -7.625, 11, 30.375}, true
	case ')': return {2.125, -7.625, 8.75, 30.375}, true
	case '*': return {1.125, 14.625, 13.75, 28.875}, true
	case '+': return {1.625, 1.125, 18, 18.625}, true
	case ',': return {1.625, -5.5, 6.125, 4.125}, true
	case '-': return {1.75, 7.625, 8.375, 10.875}, true
	case '.': return {1.75, -0.5, 5.75, 3.875}, true
	case '/': return {-0.125, 0, 12.125, 26.25}, true
	case ':': return {2, -0.5, 6.125, 15.25}, true
	case ';': return {1.625, -5.5, 6.125, 15.25}, true
	case '<': return {2.5, 1, 16, 19.125}, true
	case '=': return {1.625, 5, 18, 14.875}, true
	case '>': return {3.625, 1, 17.125, 19.125}, true
	case '?': return {2.125, -0.5, 16.875, 26.625}, true
	case '@': return {3.25, 0, 24.375, 26.25}, true
	case '[': return {4.375, -7.625, 11, 30.5}, true
	case '\\': return {-0.125, 0, 12.125, 26.25}, true
	case ']': return {1.875, -7.625, 8.5, 30.5}, true
	case '^': return {1, 13, 17, 27.5}, true
	case '_': return {-0.5, -9.375, 8.375, -7.5}, true
	case '`': return {4.375, 20.875, 11.125, 26.375}, true
	case '{': return {2.75, -7.625, 13, 30.375}, true
	case '|': return {3.5, -9.375, 5.625, 31.5}, true
	case '}': return {2.125, -7.625, 12.375, 30.375}, true
	case '~': return {1.625, 7.6, 18, 13}, true
	case '¡': return {3.625, -7.625, 7.625, 19.125}, true
	case '¢': return {3.125, -2.875, 16.375, 23.25}, true
	case '£': return {-0.125, 0, 18.5, 26.625}, true
	case '¤': return {0.875, -0.375, 18.25, 26.625}, true
	case '¥': return {1.5, 0, 18.125, 26.25}, true
	case '¦': return {3.5, -7.625, 5.625, 30.5}, true
	case '§': return {2.375, -9.5, 17.125, 26.625}, true
	case '©': return {3.125, -2.875, 24.25, 23.25}, true
	case 'ª': return {1.125, 12.875, 10.875, 26.625}, true
	case '«': return {2, 4.25, 18.875, 19}, true
	case '¬': return {1.625, 5, 18, 14.875}, true
	case 0x00AD: return {1.75, 7.625, 8.375, 10.875}, true
	case '®': return {1.125, 11.25, 15.375, 26.25}, true
	case '¯': return {5.25, 22.375, 13.875, 25.25}, true
	case '°': return {1.75, 15.375, 8.75, 26.625}, true
	case '±': return {1.625, 0, 18, 21.875}, true
	case '²': return {0.625, 10.5, 10.625, 24}, true
	case '³': return {0.625, 8.75, 10.375, 26.5}, true
	case '´': return {8.25, 20.875, 15, 26.375}, true
	case 'µ': return {2.625, -6.625, 16.375, 18.625}, true
	case '¶': return {2.25, -9.375, 20.875, 26.25}, true
	case '·': return {7.75, 7.75, 11.875, 12.125}, true
	case '¸': return {6.75, -9.5, 12.5, 1}, true
	case '¹': return {1.75, 10.5, 10.5, 24}, true
	case 'º': return {1.125, 12.625, 11.125, 26.625}, true
	case '»': return {2.5, 4.25, 19.375, 19}, true
	case '¼': return {2, -3.75, 28.75, 26.25}, true
	case '½': return {2, 0, 28.5, 26.25}, true
	case '¾': return {1.875, -3.75, 28.75, 26.5}, true
	case '¿': return {1.75, -8.125, 16.5, 19.125}, true
	case 'Æ': return {-2.125, 0, 25.5, 26.25}, true
	case 'Ð': return {0.625, 0, 18, 26.25}, true
	case '×': return {2.875, 2.5, 16.75, 17.375}, true
	case 'Ø': return {2.375, -0.375, 17.375, 26.625}, true
	case 'Þ': return {3, 0, 17.875, 26.25}, true
	case 'ß': return {1.375, -0.375, 16.875, 26.625}, true
	case 'æ': return {1.625, -0.375, 25.75, 19}, true
	case 'ð': return {2, -0.375, 15.75, 26.25}, true
	case '÷': return {1.625, 1.125, 18, 18.75}, true
	case 'ø': return {2, -0.375, 15.75, 19}, true
	case 'þ': return {2.625, -9.375, 16.375, 26.25}, true
	}
	return {}, false
}

extended_shapes :: proc(existing: map[rune][dynamic]Contour, cap, xheight_in: f64) -> map[rune][dynamic]Op {
	unit := 26.0 / cap
	xh := xheight_in * unit
	base := make(map[rune][dynamic]Op, len(existing), context.temp_allocator)
	for r, cs in existing {
		if len(cs) > 0 {
			base[r] = scale_move(ops_from_contours(cs[:], context.temp_allocator)[:], unit, unit, 0, 0, context.temp_allocator)
		}
	}
	within :: proc(base: ^map[rune][dynamic]Op, r: rune, l, b, rr, t: f64) -> [dynamic]Op {
		return place_ops(base[r][:], l, b, rr, t)
	}

	shapes := make(map[rune][dynamic]Op, 72)
	i_cs := contours_from_ops(base['i'][:], context.temp_allocator)
	shapes['ı'] = place_ops(ops_from_contours(i_cs[:1], context.temp_allocator)[:], 0, 0, 3, xh)
	for pair in ([2][2]rune{{'Ł', 'L'}, {'ł', 'l'}}) {
		up := base[pair[1]]
		left, _, _, top := ink_box(up[:])
		slash := parse_path(fmt.tprintf("M%v %v l7.8 5.5 v2.65 l-7.8 -5.5 Z", left - 2.6, top * 0.44), context.temp_allocator)
		shapes[pair[0]] = union_ops(up[:], slash[:])
	}
	shapes['Œ'] = ops_concat(
		parse_path("M0 17.5 Q0 26.4 8.1 26.4 Q11 26.4 13 25.6 L13.5 26 H27 V23.3 H16 V14.7 H25.3 V12 H16 V2.7 H27 V0 H13.5 L13 .4 Q11 -.4 8.1 -.4 Q0 -.4 0 8.5 Z", context.temp_allocator)[:],
		parse_path("M3.15 8.4 Q3.15 2.3 8.1 2.3 Q12.9 2.3 12.9 8.4 V17.6 Q12.9 23.7 8.1 23.7 Q3.15 23.7 3.15 17.6 Z", context.temp_allocator)[:])
	oe_raw := ops_concat(
		parse_path("M0 11.8 Q0 19.2 6.8 19.2 Q10.65 19.2 12.45 16.2 Q14.5 19.2 18.1 19.2 Q24.85 19.2 24.85 11.8 V8.45 H14 V6.7 Q14 2.15 18.1 2.15 Q20.75 2.15 22.1 4.85 L24.7 3.55 Q22.65 -.4 18.1 -.4 Q14.3 -.4 12.4 2.65 Q10.45 -.4 6.8 -.4 Q0 -.4 0 6.65 Z", context.temp_allocator)[:],
		oval_ops(2.9, 2.15, 10.9, 16.6, 4, 4, context.temp_allocator)[:],
		parse_path("M14 10.9 H21.95 V11.9 Q21.95 16.6 18 16.6 Q14 16.6 14 11.9 Z", context.temp_allocator)[:],
		allocator = context.temp_allocator)
	shapes['œ'] = scale_move(oe_raw[:], 1, xh / 18.8)

	caron := parse_path("M0 5.5 H2.3 L4.65 2.25 L6.95 5.5 H9.2 L5.7 0 H3.6 Z", context.temp_allocator)
	for pair in ([5][2]rune{{'Š', 'S'}, {'š', 's'}, {'Ž', 'Z'}, {'ž', 'z'}, {'Ÿ', 'Y'}}) {
		l, _, rr, top := ink_box(base[pair[1]][:])
		marks := within(&base, '¨', (l + rr) * 0.5 - 4.8, top + 1.8, (l + rr) * 0.5 + 4.8, top + 5.5) if pair[0] == 'Ÿ' else
			scale_move(caron[:], 1, 1, (l + rr) * 0.5 - 4.6, top + 1.7, context.temp_allocator)
		shapes[pair[0]] = ops_concat(base[pair[1]][:], marks[:])
	}
	shapes['ƒ'] = parse_path("M1.3 -5.8 Q5.1 -6.2 5.85 -1.15 L7.8 13.1 H4.1 L4.45 15.7 H8.1 L8.8 21 Q9.55 26.4 14.85 26.4 H16.8 L16.4 23.8 H15.1 Q12.15 23.8 11.7 20.85 L11 15.7 H14.85 L14.5 13.1 H10.65 L8.75 -1.5 Q7.75 -8.55 1 -8.4 Z")
	shapes['ˇ'] = scale_move(caron[:], 1, 1, 0, xh + 2)
	shapes['ˆ'] = scale_move(caron[:], 1, -1, 0, xh + 7.5)
	shapes['ˉ'] = within(&base, '¯', 0, xh + 4, 10, xh + 6)
	shapes['˘'] = parse_path(fmt.tprintf("M0 %v H2 Q2.3 %v 5 %v Q7.7 %v 8 %v H10 Q9.7 %v 5 %v Q.3 %v 0 %v Z",
		xh + 7, xh + 3.7, xh + 3.7, xh + 3.7, xh + 7, xh + 1.7, xh + 1.7, xh + 1.7, xh + 7))
	shapes['˙'] = within(&base, '.', 0, xh + 2, 4, xh + 6)
	shapes['˚'] = ops_concat(oval_ops(0, xh + 1, 7, xh + 8, -1, -1, context.temp_allocator)[:],
		oval_ops(1.5, xh + 2.5, 5.5, xh + 6.5, -1, -1, context.temp_allocator)[:])
	shapes['˛'] = parse_path("M4 1 H6 Q2.4 -2 2.55 -4.65 Q2.7 -6.6 5.65 -6.3 L6 -8.35 Q.25 -9.2 0 -5.45 Q-.15 -2.6 4 1 Z")
	shapes['˜'] = within(&base, '~', 0, xh + 2.4, 10.5, xh + 6.75)
	acute := within(&base, '´', 0, xh + 2, 4.25, xh + 7)
	shapes['˝'] = ops_concat(acute[:], scale_move(acute[:], x = 4.45, allocator = context.temp_allocator)[:])

	shapes['Δ'] = parse_path("M0 0 L10.2 26 H13.65 L24 0 Z M4.1 2.6 H19.9 L12 23 Z")
	shapes['Ω'] = parse_path("M0 0 V2.65 H5 Q-.4 8.35 0 16 Q.3 26.4 12.25 26.4 Q24.3 26.4 24.6 16 Q25 8.35 19.55 2.65 H24.6 V0 H15.75 V2.5 Q21.7 9.5 21.45 15.7 Q21.2 23.8 12.25 23.8 Q3.5 23.8 3.15 15.7 Q2.85 9.5 8.85 2.5 V0 Z")
	shapes['μ'] = ops_concat(base['µ'][:])
	shapes['π'] = parse_path("M0 15.8 Q2 19.5 6.75 19.5 H24 V16.8 H19.1 V4 Q19.1 2 21.25 2 H22.8 V-.2 H20.65 Q16.2 -.2 16.2 4.2 V16.8 H8 V0 H5.05 V16.8 Q2.6 17 1.2 15 Z")
	shapes['‐'] = box_ops(0, 8.1, 7, 10.65)
	shapes['–'] = box_ops(0, 8.1, 18.5, 10.65)
	shapes['—'] = box_ops(0, 8.1, 30, 10.65)
	shapes['−'] = box_ops(0, 8.1, 16, 10.65)
	qt := parse_path("M4.25 26.5 H5.5 Q2.8 23.3 2.85 21.65 Q5.15 21.4 5.15 19.5 Q5.15 17.6 3.05 17.6 Q.45 17.6 .45 20.6 Q.45 23.45 4.25 26.5 Z", context.temp_allocator)
	qt_r := scale_move(qt[:], -1, -1, 5.5, 44.1, context.temp_allocator)
	shapes['‘'] = ops_concat(qt[:])
	shapes['’'] = ops_concat(qt_r[:])
	shapes['‚'] = ops_concat(base[','][:])
	shapes['“'] = ops_concat(qt[:], scale_move(qt[:], x = 5.9, allocator = context.temp_allocator)[:])
	shapes['”'] = ops_concat(qt_r[:], scale_move(qt_r[:], x = 5.9, allocator = context.temp_allocator)[:])
	shapes['„'] = ops_concat(base[','][:], scale_move(base[','][:], x = 5.9, allocator = context.temp_allocator)[:])
	shapes['†'] = parse_path("M6.9 26 H9.8 L9.25 19.6 L16.75 20.1 V17.25 L9.25 17.8 L8.9 -5.7 H7.8 L7.45 17.8 L0 17.25 V20.1 L7.45 19.6 Z")
	shapes['‡'] = union_ops(shapes['†'][:], parse_path("M0 11.35 L8.35 10.95 L16.75 11.35 V8.5 L8.35 8.9 L0 8.5 Z", context.temp_allocator)[:])
	shapes['•'] = oval_ops(0, 5.5, 11, 16.5)
	shapes['∙'] = within(&base, '.', 0, 8, 4.1, 12.1)
	dot := within(&base, '.', 0, -0.3, 4, 3.8)
	shapes['…'] = ops_concat(dot[:], scale_move(dot[:], x = 10.5, allocator = context.temp_allocator)[:], scale_move(dot[:], x = 21, allocator = context.temp_allocator)[:])
	_, _, pct_r, _ := ink_box(base['%'][:])
	shapes['‰'] = ops_concat(base['%'][:], scale_move(place_ops(base['0'][:], 0, 0, 7.25, 11.4, context.temp_allocator)[:], x = pct_r + 0.65, allocator = context.temp_allocator)[:])
	shapes['‹'] = parse_path("M7.3 18.2 L8.15 15.9 L2.55 11 L8.15 6.1 L7.3 3.8 L0 10.05 V11.95 Z")
	shapes['›'] = scale_move(shapes['‹'][:], -1, 1, 8.15)
	shapes['⁄'] = parse_path("M0 -1 L14.5 26.8 H16.7 L2.2 -1 Z")
	euro := within(&base, 'C', 2, 0, 19, 26)
	euro = union_ops(euro[:], box_ops(0, 9, 14.25, 11, context.temp_allocator)[:])
	euro = union_ops(euro[:], box_ops(0, 14, 14.25, 16, context.temp_allocator)[:])
	shapes['€'] = euro
	shapes['™'] = ops_concat(within(&base, 'T', 0, 17, 6.45, 26)[:], within(&base, 'M', 7.65, 17, 16.1, 26)[:])
	shapes['∂'] = ops_concat(
		parse_path("M5.1 22.55 Q8.75 26.9 13.85 26.9 Q20.6 26.9 20.4 18.2 Q20.15 10.6 16.6 4.75 Q13.3 -.4 7.7 -.4 Q.65 -.4 .6 6.35 Q.65 11 4.2 14.65 Q7.4 17.85 11.65 17.85 Q15.1 17.85 17.55 15.55 Q18.6 24.45 13.3 24.45 Q9.9 24.45 6.5 21 Z", context.temp_allocator)[:],
		parse_path("M16.9 12.6 Q15.6 15.4 12.05 15.4 Q8.8 15.4 6.2 12.55 Q3.4 9.45 3.45 6.45 Q3.5 2.1 7.75 2.1 Q13.9 2.1 16.9 12.6 Z", context.temp_allocator)[:])
	shapes['∏'] = parse_path("M0 -7 V26 H23 V-7 H20 V23.2 H3 V-7 Z")
	shapes['∑'] = parse_path("M0 26 H23 V23.3 H4.25 L16.5 9.7 L4.5 -4.45 H23 V-7 H0 V-4.9 L13.1 9.7 L0 24 Z")
	shapes['√'] = parse_path("M0 5.35 L4.65 8.85 L8.35 .2 L15.2 26 H17.65 L9.1 -5 H7.25 L3.6 5.45 L.9 3.65 Z")
	shapes['∞'] = ops_concat(
		parse_path("M0 10.2 Q0 16.2 6.4 16.2 Q10.2 16.2 14.25 11.8 Q18.1 16.2 22.15 16.2 Q28.55 16.2 28.55 10.2 Q28.55 4.05 22.15 4.05 Q18.3 4.05 14.25 8.55 Q10.35 4.05 6.4 4.05 Q0 4.05 0 10.2 Z", context.temp_allocator)[:],
		parse_path("M2.45 10.2 Q2.45 6.4 6.45 6.4 Q9.35 6.4 12.75 10.2 Q9.15 13.9 6.45 13.9 Q2.45 13.9 2.45 10.2 Z M15.8 10.2 Q19.35 6.4 22.1 6.4 Q26.1 6.4 26.1 10.2 Q26.1 13.9 22.1 13.9 Q19.25 13.9 15.8 10.2 Z", context.temp_allocator)[:])
	shapes['∫'] = parse_path("M0 -6.5 H1.4 Q5.3 -6.5 5.3 -2.4 V20.4 Q5.3 26.3 11.45 26.3 H13.65 V23.75 H12 Q8.2 23.75 8.2 20.25 V-2.5 Q8.2 -9.05 1.45 -9.05 H0 Z")
	wave := within(&base, '~', 0, 10.85, 15.4, 15.5)
	shapes['≈'] = ops_concat(wave[:], scale_move(wave[:], y = -6.1, allocator = context.temp_allocator)[:])
	shapes['≠'] = union_ops(within(&base, '=', 0, 6.9, 16, 14.7)[:], parse_path("M3 3 L11.4 18.9 H13.35 L4.9 3 Z", context.temp_allocator)[:])
	shapes['≤'] = ops_concat(within(&base, '<', 0, 5.6, 15.4, 18.5)[:], box_ops(0, 1.25, 15.4, 3.35, context.temp_allocator)[:])
	shapes['≥'] = ops_concat(within(&base, '>', 0, 5.6, 15.4, 18.5)[:], box_ops(0, 1.25, 15.4, 3.35, context.temp_allocator)[:])
	shapes['◊'] = parse_path("M0 13 L8.4 26 H10.2 L18.65 13 L10.2 0 H8.4 Z M2.75 13 L9.35 3.1 L15.9 13 L9.35 22.95 Z")
	frame := ops_concat(box_ops(0, 0, 18, 18, context.temp_allocator)[:], box_ops(1.3, 1.3, 16.7, 16.7, context.temp_allocator)[:])
	shapes['☐'] = frame
	shapes['☑'] = union_ops(frame[:], parse_path("M3.65 9.75 L6.65 12.3 L9.5 9.25 Q15.65 16.1 24.7 17.8 Q16.65 13.3 9.4 4.7 Z", context.temp_allocator)[:])
	for pair in ([2][2]rune{{'ﬁ', 'i'}, {'ﬂ', 'l'}}) {
		f := base['f']
		sec := base[pair[1]]
		_, _, fr, _ := ink_box(f[:])
		sl, _, _, _ := ink_box(sec[:])
		shapes[pair[0]] = ops_concat(f[:], scale_move(sec[:], x = fr + 0.55 - sl, allocator = context.temp_allocator)[:])
	}
	shapes['∆'] = ops_concat(shapes['Δ'][:])
	shapes['Ω'] = ops_concat(shapes['Ω'][:])
	shapes['∕'] = ops_concat(shapes['⁄'][:])
	shapes['⋲'] = ops_concat(shapes['≈'][:])
	return shapes
}

// TV Nord helpers
tv_bowl :: proc(w, h: f64, rounded: f64 = 1) -> [dynamic]Op {
	radius := w * 0.49
	ry := min(h * 0.48, radius * rounded)
	return ops_concat(oval_ops(0, -TV_OVER, w, h + TV_OVER, radius, ry, context.temp_allocator)[:],
		oval_ops(TV_VSTEM, TV_HBAR - TV_OVER, w - TV_VSTEM, h - TV_HBAR + TV_OVER, radius - TV_VSTEM, ry - TV_HBAR, context.temp_allocator)[:])
}

tv_shoulder :: proc(w, h: f64, upright: f64 = TV_XHEIGHT, bottom: f64 = 0) -> [dynamic]Op {
	return parse_path(fmt.tprintf(
		"M0 %v V%v H%v V%v Q%v %v %v %v C%v %v %v %v %v %v V0 H%v V%v Q%v %v %v %v Q%v %v %v %v V%v Z",
		bottom, upright, TV_VSTEM, h - 1.6,
		w * 0.44, h + TV_OVER, w * 0.62, h + TV_OVER,
		w * 0.88, h + TV_OVER, w, h - 1.45, w, h - 4.25,
		w - TV_VSTEM, h - 4.6,
		w - TV_VSTEM, h - TV_HBAR, w * 0.59, h - TV_HBAR,
		w * 0.43, h - TV_HBAR, TV_VSTEM, h - 4.2, bottom))
}

widen_strokes :: proc(ops: []Op, gain: f64) -> [dynamic]Op {
	norm_x :: proc(a, b: Pt) -> f64 {
		dx, dy := b[0] - a[0], b[1] - a[1]
		h := math.hypot(dx, dy)
		return dy / h if h > 0 else 0
	}
	cs := orient_contours(contours_from_ops(ops, context.temp_allocator)[:], true, context.temp_allocator)
	res := make([dynamic]Contour, 0, len(cs), context.temp_allocator)
	for c in cs {
		n := len(c)
		offs := make([]f64, n, context.temp_allocator)
		for i in 0 ..< n {
			prev := c[(i + n - 1) % n]
			seg := c[i]
			n1 := norm_x(prev.pts[prev.n - 2], prev.pts[prev.n - 1])
			m1 := norm_x(seg.pts[0], seg.pts[1])
			off := m1 if math.abs(n1) < 0.01 else (n1 if math.abs(m1) < 0.01 else (n1 + m1) * 0.5)
			offs[i] = gain * off
		}
		nc := make(Contour, n, context.temp_allocator)
		for i in 0 ..< n {
			seg := c[i]
			l_off, r_off := offs[i], offs[(i + 1) % n]
			ns := Seg{n = seg.n}
			for j in 0 ..< seg.n {
				frac := f64(j) / f64(seg.n - 1)
				ns.pts[j] = {seg.pts[j][0] + l_off + (r_off - l_off) * frac, seg.pts[j][1]}
			}
			nc[i] = ns
		}
		append(&res, nc)
	}
	return ops_from_contours(res[:])
}

tv_upright_bowl :: proc() -> [dynamic]Op {
	return ops_concat(
		parse_path("M0 0 V21.375 H2.8 V15.05 Q4.3 16.78 6.45 16.78 Q10.55 16.78 10.55 11.9 V4.8 Q10.55 -.28 6.35 -.28 Q4.25 -.28 2.65 1.5 L2.5 0 Z", context.temp_allocator)[:],
		parse_path("M2.8 3.9 Q4.4 1.94 5.85 1.94 Q7.75 1.94 7.75 4.8 V11.75 Q7.75 14.6 5.8 14.6 Q4.4 14.6 2.8 12.85 Z", context.temp_allocator)[:])
}

tvnord_body_masters :: proc() -> map[rune][dynamic]Op {
	raw := conduit_masters(false)
	add_symbols(&raw)
	shapes := make(map[rune][dynamic]Op, len(raw))
	for r, ops in raw {
		if !is_ascii_alnum(r) {
			o := ops[:]
			if sb, ok := symbol_box_for(r); ok {
				o = place_ops(o, sb[0], sb[1], sb[2], sb[3], context.temp_allocator)[:]
			}
			shapes[r] = scale_move(o, 0.73, TV_HEIGHT / CAP)
			continue
		}
		sy := TV_HEIGHT / CAP if (is_ascii_upper(r) || is_ascii_digit(r) || r == 'b' || r == 'h' || r == 'k' || r == 'l') else TV_XHEIGHT / 18.625
		shapes[r] = widen_strokes(scale_move(ops[:], 0.72, sy, 0, 0, context.temp_allocator)[:], 0.30)
	}
	shapes['A'] = parse_path("M0 0 L4.55 21.375 H7.65 L12.45 0 H9.56 L8.4 5.95 H3.9 L2.72 0 Z M4.35 8.1 H7.96 L6.1 17.6 Z")
	shapes['M'] = parse_path("M0 0 V21.375 H4 L8.05 5.45 L12.1 21.375 H16.15 V0 H13.4 V17 L9.2 1.2 H6.9 L2.75 17 V0 Z")
	shapes['K'] = parse_path("M0 0 V21.375 H2.8 V11 L9.05 21.375 H12.1 L6.8 12.65 L12.9 0 H9.8 L5.05 10.05 L2.8 6.75 V0 Z")
	shapes['H'] = parse_path("M0 0 V21.375 H2.8 V12 H8.5 V21.375 H11.3 V0 H8.5 V9.8 H2.8 V0 Z")
	shapes['I'] = box_ops(0, 0, TV_VSTEM, TV_HEIGHT)
	shapes['l'] = box_ops(0, 0, TV_VSTEM, TV_HEIGHT)
	shapes['O'] = tv_bowl(11.55, TV_HEIGHT, 0.82)
	shapes['Q'] = union_ops(shapes['O'][:], parse_path("M6.8 2.5 L8.65 4 L13.1 -.9 L11.3 -2.7 Z", context.temp_allocator)[:])
	shapes['C'] = parse_path("M11.25 14.7 H8.48 V16.05 Q8.48 19.45 5.85 19.45 Q2.8 19.45 2.8 15.75 V5.55 Q2.8 1.94 5.85 1.94 Q8.48 1.94 8.48 5.3 V7.1 H11.25 V5.1 Q11.25 -.28 5.85 -.28 Q0 -.28 0 5.5 V15.8 Q0 21.66 5.85 21.66 Q11.25 21.66 11.25 16.2 Z")
	shapes['G'] = parse_path("M11.25 15.2 H8.48 V16.05 Q8.48 19.45 5.85 19.45 Q2.8 19.45 2.8 15.75 V5.55 Q2.8 1.94 5.85 1.94 Q8.48 1.94 8.48 5.3 V8.8 H5.5 V11 H11.25 V0 H9.3 L9 1.85 Q7.9 -.28 5.7 -.28 Q0 -.28 0 5.5 V15.8 Q0 21.66 5.85 21.66 Q11.25 21.66 11.25 16.2 Z")
	shapes['J'] = parse_path("M3.5 21.375 H6.3 V4.6 Q6.3 -.28 1.65 -.28 Q.5 -.28 0 0 V2.25 Q.55 2.07 1.35 2.07 Q3.5 2.07 3.5 4.65 Z")
	shapes['o'] = tv_bowl(10.25, TV_XHEIGHT, 0.78)
	shapes['0'] = tv_bowl(10.85, TV_HEIGHT, 0.84)
	shapes['b'] = tv_upright_bowl()
	shapes['d'] = scale_move(shapes['b'][:], -1, 1, 10.55)
	shapes['p'] = scale_move(shapes['b'][:], 1, -1, 0, TV_XHEIGHT)
	shapes['q'] = scale_move(shapes['p'][:], -1, 1, 10.55)
	for r in ([2]rune{'p', 'q'}) {
		for &op in shapes[r] {
			for j in 0 ..< op.n {
				if op.pts[j][1] < 0 { op.pts[j][1] *= TV_DEPTH / (TV_XHEIGHT - TV_HEIGHT) }
			}
		}
	}
	shapes['c'] = place_ops(shapes['C'][:], 0, -TV_OVER, 9.7, TV_XHEIGHT + TV_OVER)
	shapes['e'] = parse_path("M2.8 7.65 V4.85 Q2.8 1.93 5.24 1.93 Q7.75 1.93 7.75 4.8 V5.15 H10.5 V4.45 Q10.5 -.28 5.24 -.28 Q0 -.28 0 5.0 V11.55 Q0 16.78 5.24 16.78 Q10.5 16.78 10.5 11.55 V7.65 Z M2.8 9.65 H7.75 V11.6 Q7.75 14.6 5.24 14.6 Q2.8 14.6 2.8 11.6 Z")
	shapes['a'] = parse_path("M.3 11.75 Q.3 16.78 5.45 16.78 Q10.2 16.78 10.2 12.1 V0 H7.75 L7.5 1.7 Q5.7 -.28 3.75 -.28 Q0 -.28 0 4 V5.35 Q0 8.4 3.8 9.45 L7.45 10.55 V12.15 Q7.45 14.6 5.3 14.6 Q2.95 14.6 2.95 11.75 Z M7.45 8.42 L4.65 7.55 Q2.75 6.9 2.75 5.0 V4.6 Q2.75 2 4.5 2 Q6.1 2 7.45 3.65 Z")
	shapes['s'] = parse_path("M9.5 11.7 H6.9 V12.35 Q6.9 14.65 4.95 14.65 Q2.7 14.65 2.7 12.5 Q2.7 10.95 4.55 9.85 L6.8 8.55 Q9.75 6.8 9.75 4.1 Q9.75 -.28 4.88 -.28 Q0 -.28 0 4.5 V5.1 H2.7 V4.28 Q2.7 1.85 4.88 1.85 Q7.07 1.85 7.07 4.12 Q7.07 5.7 5.25 6.8 L3.25 8 Q0 9.85 0 12.5 Q0 16.78 4.95 16.78 Q9.5 16.78 9.5 12.35 Z")
	shapes['v'] = parse_path("M0 16.5 H2.85 L5.25 2.95 L7.95 16.5 H10.75 L6.75 0 H3.8 Z")
	shapes['f'] = parse_path("M1.8 0 V14.35 H0 V16.5 H1.8 V17.85 Q1.8 21.7 5.7 21.7 H7.35 V19.48 H6.1 Q4.6 19.48 4.6 17.83 V16.5 H7.3 V14.35 H4.6 V0 Z")
	shapes['n'] = tv_shoulder(10.35, TV_XHEIGHT)
	shapes['h'] = tv_shoulder(10.35, TV_XHEIGHT, TV_HEIGHT)
	shapes['u'] = scale_move(shapes['n'][:], -1, -1, 10.35, TV_XHEIGHT)
	shapes['m'] = scale_move(raw['m'][:], 0.75, TV_XHEIGHT / 18.625)
	shapes['i'] = ops_concat(box_ops(0, 0, TV_VSTEM, TV_XHEIGHT, context.temp_allocator)[:], box_ops(0, TV_HEIGHT - 2.75, TV_VSTEM, TV_HEIGHT, context.temp_allocator)[:])
	shapes['j'] = ops_concat(parse_path("M2.45 16.5 H5.25 V-2.6 Q5.25 -6.55 1.8 -6.55 H0 V-4.4 H.85 Q2.45 -4.4 2.45 -2.5 Z", context.temp_allocator)[:],
		box_ops(2.45, TV_HEIGHT - 2.75, 5.25, TV_HEIGHT, context.temp_allocator)[:])
	shapes['g'] = ops_concat(
		parse_path("M8.8 15.55 Q10 17.75 12.6 17.75 V15.2 Q11.05 15.4 10 14.55 Q10.6 13.25 10.6 11.2 V10 Q10.6 5.5 5.55 5.5 Q4.3 5.5 3.5 5.7 Q2.2 4.7 2.7 3.85 Q2.98 3.1 5.1 2.8 L8.05 2.28 Q12.25 1.45 12.25 -1.8 Q12.25 -6.7 5.55 -6.7 Q-.2 -6.7 -.2 -3.15 Q-.2 -.9 2.5 .55 Q.2 1.25 .2 3.2 Q.2 4.85 2.2 6.45 Q0 7.9 0 10.6 V11.8 Q0 16.78 5.5 16.78 Q7.55 16.78 8.8 15.55 Z", context.temp_allocator)[:],
		oval_ops(2.7, 7.55, 7.9, 14.76, 2.55, 2.4, context.temp_allocator)[:],
		parse_path("M4.6 -.25 Q2.4 -1.15 2.4 -2.95 Q2.4 -4.65 5.8 -4.65 Q9.55 -4.65 9.55 -2.4 Q9.55 -1.15 7.75 -.8 Z", context.temp_allocator)[:])
	shapes['y'] = parse_path("M0 16.5 H2.94 L5.94 4.1 L8.65 16.5 H11.5 L6.52 -2.78 Q5.55 -6.55 2.4 -6.55 H.5 V-4.38 H1.75 Q3.5 -4.38 3.98 -2.3 L4.6 .15 Z")
	shapes['t'] = parse_path("M2.15 19.9 L4.95 20.6 V16.5 H8.3 V14.38 H4.95 V4 Q4.95 1.8 7.15 2 H8.3 V.02 Q6.8 -.28 5.85 -.28 Q2.15 -.28 2.15 3.65 V14.38 H0 V16.5 H2.15 Z")
	shapes['('] = parse_path("M5.3 22.0 H7.8 Q3.72 14.2 3.72 10.7 Q3.72 4.1 7.8 -1.8 H5.3 Q1.05 4.5 1.05 10.7 Q1.05 16.2 5.3 22 Z")
	shapes[')'] = scale_move(shapes['('][:], -1, 1, 7.8)
	shapes['2'] = parse_path("M0 15.05 V16.2 Q0 21.65 5.35 21.65 Q10.65 21.65 10.65 16.15 Q10.65 13.1 8.7 10.55 L5.15 6.0 Q3.5 3.85 3.25 2.22 H10.65 V0 H0 Q0 3.65 2.42 6.95 L6.5 12.3 Q7.85 14.35 7.85 16.15 Q7.85 19.45 5.35 19.45 Q2.8 19.45 2.8 16.2 V15.05 Z")
	shapes['3'] = parse_path("M0 15.6 V16.5 Q0 21.65 5.4 21.65 Q10.55 21.65 10.55 16.45 V15.5 Q10.55 12.05 7.95 10.95 Q10.85 9.95 10.85 6.47 V5.35 Q10.85 -.28 5.4 -.28 Q0 -.28 0 4.97 V6 H2.8 V5.05 Q2.8 1.92 5.4 1.92 Q8.05 1.92 8.05 5.3 V6.58 Q8.05 9.65 5.25 9.65 H3.12 V11.9 H5.25 Q7.78 11.9 7.78 15.35 V16.4 Q7.78 19.45 5.4 19.45 Q2.8 19.45 2.8 16.5 V15.6 Z")
	shapes['1'] = parse_path("M0 17.6 L4.45 21.375 H6.2 V2.2 H10 V0 H.05 V2.2 H3.4 V17.8 L1.1 15.95 Z")
	shapes['7'] = parse_path("M0 21.375 H10.85 V19.6 Q5.05 9.6 5.05 0 H2.02 Q2.45 9.6 7.85 19.17 H0 Z")
	shapes['6'] = ops_concat(
		parse_path("M10.85 15.7 H8.05 V16.9 Q8.05 19.47 5.55 19.47 Q2.8 19.47 2.8 15.8 V11.7 Q4.15 13.6 6.55 13.6 Q10.85 13.6 10.85 8.55 V5.55 Q10.85 -.28 5.48 -.28 Q0 -.28 0 5.5 V15.6 Q0 21.66 5.55 21.66 Q10.85 21.66 10.85 16.6 Z", context.temp_allocator)[:],
		oval_ops(2.8, 1.92, 8.05, 11.45, 2.6, 2.8, context.temp_allocator)[:])
	shapes['9'] = scale_move(shapes['6'][:], -1, -1, 10.85, TV_HEIGHT)

	dot := box_ops(0, 0, TV_VSTEM, 3.0)
	comma := parse_path("M0 3 H2.8 V.5 Q2.8 -1.75 .6 -3.45 H-.4 Q.98 -1.6 1 0 H0 Z")
	upper := scale_move(dot[:], y = 12.85, allocator = context.temp_allocator)
	shapes['.'] = dot
	shapes[','] = comma
	shapes[':'] = ops_concat(dot[:], upper[:])
	shapes[';'] = ops_concat(comma[:], upper[:])
	shapes['!'] = ops_concat(dot[:], parse_path("M0 21.375 H2.8 V13 L2.25 5.2 H.55 L0 13 Z", context.temp_allocator)[:])

	// body_punctuation
	shapes['+'] = parse_path("M0 7.4 H5.65 V1.72 H7.95 V7.4 H13.7 V9.7 H7.95 V15.38 H5.65 V9.7 H0 Z")
	shapes['-'] = box_ops(0, 7.6, 6.5, 9.9)
	shapes['_'] = box_ops(0, -5.9, 16.5, -3.6)
	shapes['='] = ops_concat(box_ops(0, 4.95, 13.7, 7.2, context.temp_allocator)[:], box_ops(0, 10.35, 13.7, 12.6, context.temp_allocator)[:])
	shapes['<'] = parse_path("M13.7 15.4 V12.7 L3.6 8.45 L13.7 4.25 V1.6 L0 7.35 V9.55 Z")
	shapes['>'] = scale_move(shapes['<'][:], -1, 1, 13.7)
	shapes['|'] = box_ops(0, -3, 2.5, 24.7)
	shapes['/'] = parse_path("M0 -1 L4.6 22.35 H7.15 L2.55 -1 Z")
	shapes['\\'] = scale_move(shapes['/'][:], -1, 1, 7.15)
	shapes['['] = parse_path("M0 -1 V22.35 H5.7 V20.2 H2.65 V1.15 H5.7 V-1 Z")
	shapes[']'] = scale_move(shapes['['][:], -1, 1, 5.7)
	shapes['{'] = parse_path("M7.65 22.35 V20.25 H6.4 Q5.05 20.25 5.05 18.4 V14.4 Q5.05 11.5 2.85 10.7 Q5.05 9.9 5.05 7.3 V2.85 Q5.05 1.13 6.4 1.13 H7.65 V-1 H5.6 Q2.4 -1 2.4 2.5 V7.25 Q2.4 9.45 0 9.55 V11.7 Q2.4 11.8 2.4 14.3 V18.85 Q2.4 22.35 5.6 22.35 Z")
	shapes['}'] = scale_move(shapes['{'][:], -1, 1, 7.65)
	shapes['\''] = box_ops(0, 15.7, 2.25, 23.4)
	shapes['"'] = ops_concat(shapes['\''][:], scale_move(shapes['\''][:], x = 4.3, allocator = context.temp_allocator)[:])
	shapes['`'] = parse_path("M0 22.35 H3 L5.05 18.35 H3.15 Z")
	shapes['^'] = parse_path("M0 13.4 L5.05 22.2 H7.4 L12.55 13.4 H9.8 L6.25 19.75 L2.75 13.4 Z")
	star_sb := strings.builder_make(context.temp_allocator)
	crest := [2]Pt{{0, 4.3}, {1.05, 1.4}}
	for arm in 0 ..< 5 {
		ang := f64(arm) * 2.0 * math.PI / 5.0
		ca, sa := math.cos(ang), math.sin(ang)
		for p, pi in crest {
			px := p[0] * ca - p[1] * sa
			py := 19.1 + p[0] * sa + p[1] * ca
			if arm == 0 && pi == 0 { fmt.sbprintf(&star_sb, "M%v %v", px, py) } else { fmt.sbprintf(&star_sb, " L%v %v", px, py) }
		}
	}
	strings.write_string(&star_sb, " Z")
	shapes['*'] = parse_path(strings.to_string(star_sb))
	small := ops_concat(oval_ops(0, 0, 7.15, 12.2, 3.57, 3.1, context.temp_allocator)[:],
		oval_ops(2.15, 1.9, 5, 10.3, 1.425, 1.3, context.temp_allocator)[:], allocator = context.temp_allocator)
	shapes['%'] = ops_concat(scale_move(small[:], y = 9.375, allocator = context.temp_allocator)[:],
		scale_move(small[:], x = 12.85, allocator = context.temp_allocator)[:],
		parse_path("M4 -.15 L14.7 21.6 H17 L6.35 -.15 Z", context.temp_allocator)[:])
	shapes['@'] = ops_concat(
		parse_path("M25.5 10.9 Q25.45 4.2 20.1 2.6 Q16.2 1.55 15.35 4.55 Q12.95 1.95 10.15 2.35 Q6.35 2.7 6.45 7.45 Q6.5 11.9 9.8 14.2 Q12.55 16.15 15.55 14.55 L16.05 15.2 H18.8 L17.15 6.6 Q16.65 3.8 18.65 4.05 Q22.95 4.7 23.1 10.9 Q23.2 18.55 14.7 18.65 Q4.3 18.95 2.75 8.8 Q.9 -.1 6.45 -2.6 Q10.9 -4.85 19.6 -2.7 L20 -5 Q10.1 -7.4 4.95 -4.85 Q-1.5 -1.45 .25 8.9 Q2.15 21.15 14.9 20.9 Q25.85 20.8 25.5 10.9 Z", context.temp_allocator)[:],
		parse_path("M15.75 12.7 Q13.85 14.05 12.1 13.2 Q9.65 12.05 9.1 8.8 Q8.45 5.2 10.65 4.8 Q12.8 4.3 14.75 7.1 Z", context.temp_allocator)[:])
	return shapes
}
