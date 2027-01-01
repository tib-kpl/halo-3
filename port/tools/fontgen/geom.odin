#+feature dynamic-literals
package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"

UPM :: 1000
MASTER :: 32
UNIT :: f64(UPM) / f64(MASTER)

CAP :: 26.25
X_HEIGHT :: 18.625
DESCENDER :: -9.375
OVERSHOOT :: 0.375
STEM :: 3.06
BAR :: 2.87
INK_SCALE_X :: 1.125
INK_SCALE_Y :: 1.035
ROUND_OVERSHOOT :: (12.0 / 15.0) / INK_SCALE_Y

TV_HEIGHT :: 21.375
TV_XHEIGHT :: 16.5
TV_DEPTH :: -6.375
TV_VSTEM :: 2.8
TV_HBAR :: 2.2
TV_OVER :: 0.28

fu :: proc(v: f64) -> int {
	return int(math.round(v * UNIT))
}

Pt :: [2]f64

OpKind :: enum {
	MoveTo,
	LineTo,
	QCurveTo,
	CurveTo,
	ClosePath,
}

Op :: struct {
	kind: OpKind,
	pts:  [3]Pt,
	n:    int,
}

Seg :: struct {
	pts: [4]Pt,
	n:   int, // 2=line, 3=quad, 4=cubic
}

Contour :: [dynamic]Seg

ops_concat :: proc(lists: ..[]Op, allocator := context.allocator) -> [dynamic]Op {
	total := 0
	for l in lists do total += len(l)
	out := make([dynamic]Op, 0, total, allocator)
	for l in lists do append(&out, ..l)
	return out
}

// SVG path parser supporting M/m, L/l, H/h, V/v, Q/q, C/c, A/a, Z/z.
parse_path :: proc(d: string, allocator := context.allocator) -> [dynamic]Op {
	ops := make([dynamic]Op, 0, 32, allocator)
	n := len(d)
	i := 0

	skip_ws_comma :: proc(s: string, p: ^int) {
		for p^ < len(s) {
			c := s[p^]
			if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == ',' {
				p^ += 1
			} else {
				break
			}
		}
	}

	is_cmd :: proc(c: u8) -> bool {
		switch c {
		case 'M', 'm', 'L', 'l', 'H', 'h', 'V', 'v', 'Q', 'q', 'C', 'c', 'A', 'a', 'Z', 'z':
			return true
		}
		return false
	}

	read_num :: proc(s: string, p: ^int) -> (f64, bool) {
		skip_ws_comma(s, p)
		if p^ >= len(s) do return 0, false
		start := p^
		if s[p^] == '+' || s[p^] == '-' do p^ += 1
		has_digit := false
		for p^ < len(s) && s[p^] >= '0' && s[p^] <= '9' {
			has_digit = true
			p^ += 1
		}
		if p^ < len(s) && s[p^] == '.' {
			p^ += 1
			for p^ < len(s) && s[p^] >= '0' && s[p^] <= '9' {
				has_digit = true
				p^ += 1
			}
		}
		if !has_digit {
			p^ = start
			return 0, false
		}
		if p^ < len(s) && (s[p^] == 'e' || s[p^] == 'E') {
			save := p^
			p^ += 1
			if p^ < len(s) && (s[p^] == '+' || s[p^] == '-') do p^ += 1
			ed := false
			for p^ < len(s) && s[p^] >= '0' && s[p^] <= '9' {
				ed = true
				p^ += 1
			}
			if !ed do p^ = save
		}
		v, ok := strconv.parse_f64(s[start:p^])
		return v, ok
	}

	read_flag :: proc(s: string, p: ^int) -> (int, bool) {
		skip_ws_comma(s, p)
		if p^ >= len(s) do return 0, false
		if s[p^] == '0' { p^ += 1; return 0, true }
		if s[p^] == '1' { p^ += 1; return 1, true }
		return 0, false
	}

	// W3C SVG elliptical arc to cubic Bezier conversion
	emit_arc :: proc(ops: ^[dynamic]Op, p0: Pt, rx_in, ry_in, phi_deg: f64, large_arc, sweep: int, p1: Pt) {
		if math.abs(p0[0] - p1[0]) < 1e-12 && math.abs(p0[1] - p1[1]) < 1e-12 do return
		rx := math.abs(rx_in)
		ry := math.abs(ry_in)
		if rx < 1e-12 || ry < 1e-12 {
			append(ops, Op{kind = .LineTo, pts = {p1, {}, {}}, n = 1})
			return
		}
		phi := phi_deg * math.PI / 180.0
		cp, sp := math.cos(phi), math.sin(phi)
		dx2 := (p0[0] - p1[0]) * 0.5
		dy2 := (p0[1] - p1[1]) * 0.5
		x1p := cp * dx2 + sp * dy2
		y1p := -sp * dx2 + cp * dy2

		lam := (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
		if lam > 1.0 {
			s := math.sqrt(lam)
			rx *= s
			ry *= s
		}
		rx2, ry2 := rx * rx, ry * ry
		x1p2, y1p2 := x1p * x1p, y1p * y1p
		num := max(0.0, rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2)
		den := rx2 * y1p2 + ry2 * x1p2
		coef := math.sqrt(num / den) if den > 1e-18 else 0.0
		if large_arc == sweep do coef = -coef
		cxp := coef * (rx * y1p / ry)
		cyp := coef * (-ry * x1p / rx)
		cx := cp * cxp - sp * cyp + (p0[0] + p1[0]) * 0.5
		cy := sp * cxp + cp * cyp + (p0[1] + p1[1]) * 0.5

		vec_ang :: proc(ux, uy, vx, vy: f64) -> f64 {
			dot := ux * vx + uy * vy
			mag := math.sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
			if mag < 1e-18 do return 0
			c := clamp(dot / mag, -1.0, 1.0)
			ang := math.acos(c)
			if ux * vy - uy * vx < 0 do ang = -ang
			return ang
		}

		ux := (x1p - cxp) / rx
		uy := (y1p - cyp) / ry
		vx := (-x1p - cxp) / rx
		vy := (-y1p - cyp) / ry
		theta1 := vec_ang(1, 0, ux, uy)
		dtheta := vec_ang(ux, uy, vx, vy)
		if sweep == 0 && dtheta > 0 do dtheta -= 2.0 * math.PI
		if sweep == 1 && dtheta < 0 do dtheta += 2.0 * math.PI

		nseg := max(1, int(math.ceil(math.abs(dtheta) / (math.PI * 0.5))))
		delta := dtheta / f64(nseg)
		alpha := math.sin(delta) * (math.sqrt(4.0 + 3.0 * math.tan(delta * 0.5) * math.tan(delta * 0.5)) - 1.0) / 3.0

		t := theta1
		for s in 0 ..< nseg {
			t2 := t + delta
			ct1, st1 := math.cos(t), math.sin(t)
			ct2, st2 := math.cos(t2), math.sin(t2)
			e1x, e1y := rx * ct1, ry * st1
			e2x, e2y := rx * ct2, ry * st2
			d1x, d1y := -rx * st1, ry * ct1
			d2x, d2y := -rx * st2, ry * ct2
			q1x, q1y := e1x + alpha * d1x, e1y + alpha * d1y
			q2x, q2y := e2x - alpha * d2x, e2y - alpha * d2y
			c1 := Pt{cp * q1x - sp * q1y + cx, sp * q1x + cp * q1y + cy}
			c2 := Pt{cp * q2x - sp * q2y + cx, sp * q2x + cp * q2y + cy}
			ep := p1 if s == nseg - 1 else Pt{cp * e2x - sp * e2y + cx, sp * e2x + cp * e2y + cy}
			append(ops, Op{kind = .CurveTo, pts = {c1, c2, ep}, n = 3})
			t = t2
		}
	}

	cur := Pt{0, 0}
	start := Pt{0, 0}
	cmd: u8 = 0
	parse_loop: for {
		skip_ws_comma(d, &i)
		if i >= n do break
		if is_cmd(d[i]) {
			cmd = d[i]
			i += 1
		}
		switch cmd {
		case 'M', 'm':
			x, ok1 := read_num(d, &i)
			y, ok2 := read_num(d, &i)
			if !ok1 || !ok2 do break parse_loop
			if cmd == 'm' { cur = {cur[0] + x, cur[1] + y} } else { cur = {x, y} }
			start = cur
			append(&ops, Op{kind = .MoveTo, pts = {cur, {}, {}}, n = 1})
			cmd = 'l' if cmd == 'm' else 'L'
		case 'L', 'l':
			x, ok1 := read_num(d, &i)
			y, ok2 := read_num(d, &i)
			if !ok1 || !ok2 do break parse_loop
			if cmd == 'l' { cur = {cur[0] + x, cur[1] + y} } else { cur = {x, y} }
			append(&ops, Op{kind = .LineTo, pts = {cur, {}, {}}, n = 1})
		case 'H', 'h':
			x, ok := read_num(d, &i)
			if !ok do break parse_loop
			cur[0] = cur[0] + x if cmd == 'h' else x
			append(&ops, Op{kind = .LineTo, pts = {cur, {}, {}}, n = 1})
		case 'V', 'v':
			y, ok := read_num(d, &i)
			if !ok do break parse_loop
			cur[1] = cur[1] + y if cmd == 'v' else y
			append(&ops, Op{kind = .LineTo, pts = {cur, {}, {}}, n = 1})
		case 'Q', 'q':
			x1, ok1 := read_num(d, &i)
			y1, ok2 := read_num(d, &i)
			x, ok3 := read_num(d, &i)
			y, ok4 := read_num(d, &i)
			if !ok1 || !ok2 || !ok3 || !ok4 do break parse_loop
			p1 := Pt{cur[0] + x1, cur[1] + y1} if cmd == 'q' else Pt{x1, y1}
			p2 := Pt{cur[0] + x, cur[1] + y} if cmd == 'q' else Pt{x, y}
			cur = p2
			append(&ops, Op{kind = .QCurveTo, pts = {p1, p2, {}}, n = 2})
		case 'C', 'c':
			x1, ok1 := read_num(d, &i)
			y1, ok2 := read_num(d, &i)
			x2, ok3 := read_num(d, &i)
			y2, ok4 := read_num(d, &i)
			x, ok5 := read_num(d, &i)
			y, ok6 := read_num(d, &i)
			if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || !ok6 do break parse_loop
			p1 := Pt{cur[0] + x1, cur[1] + y1} if cmd == 'c' else Pt{x1, y1}
			p2 := Pt{cur[0] + x2, cur[1] + y2} if cmd == 'c' else Pt{x2, y2}
			p3 := Pt{cur[0] + x, cur[1] + y} if cmd == 'c' else Pt{x, y}
			cur = p3
			append(&ops, Op{kind = .CurveTo, pts = {p1, p2, p3}, n = 3})
		case 'A', 'a':
			rx, ok1 := read_num(d, &i)
			ry, ok2 := read_num(d, &i)
			rot, ok3 := read_num(d, &i)
			la, ok4 := read_flag(d, &i)
			sw, ok5 := read_flag(d, &i)
			x, ok6 := read_num(d, &i)
			y, ok7 := read_num(d, &i)
			if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || !ok6 || !ok7 do break parse_loop
			p1 := Pt{cur[0] + x, cur[1] + y} if cmd == 'a' else Pt{x, y}
			emit_arc(&ops, cur, rx, ry, rot, la, sw, p1)
			cur = p1
		case 'Z', 'z':
			append(&ops, Op{kind = .ClosePath, n = 0})
			cur = start
			cmd = 0
		case:
			break parse_loop
		}
	}
	return ops
}

scale_move :: proc(ops: []Op, sx: f64 = 1, sy: f64 = 1, x: f64 = 0, y: f64 = 0, allocator := context.allocator) -> [dynamic]Op {
	out := make([dynamic]Op, len(ops), allocator)
	for op, i in ops {
		o := op
		for j in 0 ..< op.n {
			o.pts[j] = {op.pts[j][0] * sx + x, op.pts[j][1] * sy + y}
		}
		out[i] = o
	}
	return out
}

box_ops :: proc(l, b, r, t: f64, allocator := context.allocator) -> [dynamic]Op {
	return parse_path(fmt.tprintf("M%v %vH%vV%vH%vZ", l, b, r, t, l), allocator)
}

oval_ops :: proc(l, b, r, t: f64, rx_in: f64 = -1, ry_in: f64 = -1, allocator := context.allocator) -> [dynamic]Op {
	rx := min((r - l) * 0.5, rx_in if rx_in >= 0 else (r - l) * 0.5)
	ry := min((t - b) * 0.5, ry_in if ry_in >= 0 else (t - b) * 0.5)
	k := 4.0 * (math.SQRT_TWO - 1.0) / 3.0
	return parse_path(fmt.tprintf(
		"M%v %v H%v C%v %v %v %v %v %v V%v C%v %v %v %v %v %v H%v C%v %v %v %v %v %v V%v C%v %v %v %v %v %v Z",
		l + rx, t, r - rx,
		r - rx + k * rx, t, r, t - ry + k * ry, r, t - ry,
		b + ry,
		r, b + ry - k * ry, r - rx + k * rx, b, r - rx, b,
		l + rx,
		l + rx - k * rx, b, l, b + ry - k * ry, l, b + ry,
		t - ry,
		l, t - ry + k * ry, l + rx - k * rx, t, l + rx, t,
	), allocator)
}

ring_ops :: proc(w, h: f64, stem: f64 = STEM, bar: f64 = BAR, overshoot: f64 = OVERSHOOT, allocator := context.allocator) -> [dynamic]Op {
	rx := min(w * 0.5, 6.85)
	ry := min((h + 2.0 * overshoot) * 0.5, 7.15)
	b, t := -overshoot, h + overshoot
	outer := oval_ops(0, b, w, t, rx, ry, context.temp_allocator)
	inner := oval_ops(stem, b + bar, w - stem, t - bar, rx - stem, ry - bar, context.temp_allocator)
	return ops_concat(outer[:], inner[:], allocator = allocator)
}

round7 :: proc(v: f64) -> f64 {
	return math.round(v * 1e7) / 1e7
}

contours_from_ops :: proc(ops: []Op, allocator := context.allocator) -> [dynamic]Contour {
	out := make([dynamic]Contour, 0, 4, allocator)
	segs := make([dynamic]Seg, 0, 16, allocator)
	has_start := false
	start, last: Pt

	finish :: proc(out: ^[dynamic]Contour, segs: ^[dynamic]Seg, start, last: Pt, allocator := context.allocator) {
		if len(segs) > 0 {
			if last != start {
				append(segs, Seg{pts = {last, start, {}, {}}, n = 2})
			}
			c := make(Contour, len(segs), allocator)
			copy(c[:], segs[:])
			append(out, c)
			clear(segs)
		}
	}

	for op in ops {
		pts: [3]Pt
		for j in 0 ..< op.n {
			pts[j] = {round7(op.pts[j][0]), round7(op.pts[j][1])}
		}
		switch op.kind {
		case .MoveTo:
			finish(&out, &segs, start, last, allocator)
			start = pts[0]
			last = pts[0]
			has_start = true
		case .LineTo:
			if has_start && pts[0] != last {
				append(&segs, Seg{pts = {last, pts[0], {}, {}}, n = 2})
				last = pts[0]
			}
		case .QCurveTo:
			if has_start && (pts[0] != last || pts[1] != last) {
				append(&segs, Seg{pts = {last, pts[0], pts[1], {}}, n = 3})
				last = pts[1]
			}
		case .CurveTo:
			if has_start && (pts[0] != last || pts[1] != last || pts[2] != last) {
				append(&segs, Seg{pts = {last, pts[0], pts[1], pts[2]}, n = 4})
				last = pts[2]
			}
		case .ClosePath:
			finish(&out, &segs, start, last, allocator)
			has_start = false
		}
	}
	finish(&out, &segs, start, last, allocator)
	return out
}

ops_from_contours :: proc(cs: []Contour, allocator := context.allocator) -> [dynamic]Op {
	out := make([dynamic]Op, 0, 32, allocator)
	for c in cs {
		if len(c) == 0 do continue
		append(&out, Op{kind = .MoveTo, pts = {c[0].pts[0], {}, {}}, n = 1})
		for s in c {
			switch s.n {
			case 2: append(&out, Op{kind = .LineTo, pts = {s.pts[1], {}, {}}, n = 1})
			case 3: append(&out, Op{kind = .QCurveTo, pts = {s.pts[1], s.pts[2], {}}, n = 2})
			case 4: append(&out, Op{kind = .CurveTo, pts = {s.pts[1], s.pts[2], s.pts[3]}, n = 3})
			}
		}
		append(&out, Op{kind = .ClosePath, n = 0})
	}
	return out
}

seg_eval :: proc(s: Seg, t: f64) -> Pt {
	mt := 1.0 - t
	switch s.n {
	case 2:
		return {mt * s.pts[0][0] + t * s.pts[1][0], mt * s.pts[0][1] + t * s.pts[1][1]}
	case 3:
		a, b, c := mt * mt, 2.0 * mt * t, t * t
		return {
			a * s.pts[0][0] + b * s.pts[1][0] + c * s.pts[2][0],
			a * s.pts[0][1] + b * s.pts[1][1] + c * s.pts[2][1],
		}
	case 4:
		a, b, c, d := mt * mt * mt, 3.0 * mt * mt * t, 3.0 * mt * t * t, t * t * t
		return {
			a * s.pts[0][0] + b * s.pts[1][0] + c * s.pts[2][0] + d * s.pts[3][0],
			a * s.pts[0][1] + b * s.pts[1][1] + c * s.pts[2][1] + d * s.pts[3][1],
		}
	}
	return s.pts[0]
}

seg_split :: proc(s: Seg, t: f64) -> (Seg, Seg) {
	lerp :: proc(a, b: Pt, t: f64) -> Pt { return {a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t} }
	switch s.n {
	case 2:
		m := lerp(s.pts[0], s.pts[1], t)
		return Seg{pts = {s.pts[0], m, {}, {}}, n = 2}, Seg{pts = {m, s.pts[1], {}, {}}, n = 2}
	case 3:
		p01 := lerp(s.pts[0], s.pts[1], t)
		p12 := lerp(s.pts[1], s.pts[2], t)
		p012 := lerp(p01, p12, t)
		return Seg{pts = {s.pts[0], p01, p012, {}}, n = 3}, Seg{pts = {p012, p12, s.pts[2], {}}, n = 3}
	case 4:
		p01 := lerp(s.pts[0], s.pts[1], t)
		p12 := lerp(s.pts[1], s.pts[2], t)
		p23 := lerp(s.pts[2], s.pts[3], t)
		p012 := lerp(p01, p12, t)
		p123 := lerp(p12, p23, t)
		p0123 := lerp(p012, p123, t)
		return Seg{pts = {s.pts[0], p01, p012, p0123}, n = 4}, Seg{pts = {p0123, p123, p23, s.pts[3]}, n = 4}
	}
	return s, s
}

seg_split_multi :: proc(s: Seg, ts: []f64, allocator := context.temp_allocator) -> [dynamic]Seg {
	out := make([dynamic]Seg, 0, len(ts) + 1, allocator)
	cur := s
	prev_t := 0.0
	for t in ts {
		if t <= prev_t + 1e-9 || t >= 1.0 - 1e-9 do continue
		local_t := (t - prev_t) / (1.0 - prev_t)
		left, right := seg_split(cur, local_t)
		append(&out, left)
		cur = right
		prev_t = t
	}
	append(&out, cur)
	return out
}

seg_bbox :: proc(s: Seg) -> (f64, f64, f64, f64) {
	lx, ly := s.pts[0][0], s.pts[0][1]
	rx, ry := lx, ly
	for i in 1 ..< s.n {
		p := s.pts[i]
		if p[0] < lx do lx = p[0]
		if p[0] > rx do rx = p[0]
		if p[1] < ly do ly = p[1]
		if p[1] > ry do ry = p[1]
	}
	return lx, ly, rx, ry
}

seg_exact_bbox :: proc(s: Seg) -> (f64, f64, f64, f64) {
	lx := min(s.pts[0][0], s.pts[s.n - 1][0])
	rx := max(s.pts[0][0], s.pts[s.n - 1][0])
	ly := min(s.pts[0][1], s.pts[s.n - 1][1])
	ry := max(s.pts[0][1], s.pts[s.n - 1][1])
	if s.n == 3 {
		for axis in 0 ..< 2 {
			p0, p1, p2 := s.pts[0][axis], s.pts[1][axis], s.pts[2][axis]
			den := p0 - 2 * p1 + p2
			if math.abs(den) > 1e-12 {
				t := (p0 - p1) / den
				if t > 0 && t < 1 {
					v := seg_eval(s, t)
					if v[0] < lx do lx = v[0]
					if v[0] > rx do rx = v[0]
					if v[1] < ly do ly = v[1]
					if v[1] > ry do ry = v[1]
				}
			}
		}
	} else if s.n == 4 {
		for axis in 0 ..< 2 {
			p0, p1, p2, p3 := s.pts[0][axis], s.pts[1][axis], s.pts[2][axis], s.pts[3][axis]
			a := -p0 + 3 * p1 - 3 * p2 + p3
			b := 2 * (p0 - 2 * p1 + p2)
			c := p1 - p0
			roots: [2]f64
			nr := 0
			if math.abs(a) < 1e-12 {
				if math.abs(b) > 1e-12 {
					roots[0] = -c / b
					nr = 1
				}
			} else {
				disc := b * b - 4 * a * c
				if disc >= 0 {
					sq := math.sqrt(disc)
					roots[0] = (-b - sq) / (2 * a)
					roots[1] = (-b + sq) / (2 * a)
					nr = 2
				}
			}
			for k in 0 ..< nr {
				if roots[k] > 0 && roots[k] < 1 {
					v := seg_eval(s, roots[k])
					if v[0] < lx do lx = v[0]
					if v[0] > rx do rx = v[0]
					if v[1] < ly do ly = v[1]
					if v[1] > ry do ry = v[1]
				}
			}
		}
	}
	return lx, ly, rx, ry
}

ink_box :: proc(ops: []Op) -> (f64, f64, f64, f64) {
	cs := contours_from_ops(ops, context.temp_allocator)
	lx, ly: f64 = 1e30, 1e30
	rx, ry: f64 = -1e30, -1e30
	found := false
	for c in cs {
		for s in c {
			slx, sly, srx, sry := seg_exact_bbox(s)
			if !found || slx < lx do lx = slx
			if !found || sly < ly do ly = sly
			if !found || srx > rx do rx = srx
			if !found || sry > ry do ry = sry
			found = true
		}
	}
	if !found do return 0, 0, 0, 0
	return lx, ly, rx, ry
}

place_ops :: proc(ops: []Op, l_dst, b_dst, r_dst, t_dst: f64, allocator := context.allocator) -> [dynamic]Op {
	l, b, r, t := ink_box(ops)
	sx := (r_dst - l_dst) / (r - l)
	sy := (t_dst - b_dst) / (t - b)
	return scale_move(ops, sx, sy, l_dst - l * sx, b_dst - b * sy, allocator)
}

polygon_from_contour :: proc(c: Contour, allocator := context.temp_allocator) -> [dynamic]Pt {
	pts := make([dynamic]Pt, 0, len(c) * 16, allocator)
	for s in c {
		for i in 0 ..< 16 {
			append(&pts, seg_eval(s, f64(i) / 16.0))
		}
	}
	return pts
}

poly_area :: proc(pts: []Pt) -> f64 {
	n := len(pts)
	if n < 3 do return 0
	acc := 0.0
	for i in 0 ..< n {
		j := (i + 1) % n
		acc += pts[i][0] * pts[j][1] - pts[i][1] * pts[j][0]
	}
	return 0.5 * acc
}

contains_point :: proc(pts: []Pt, p: Pt) -> bool {
	n := len(pts)
	inside := false
	x, y := p[0], p[1]
	for i in 0 ..< n {
		a := pts[i]
		b := pts[(i + 1) % n]
		if (a[1] > y) != (b[1] > y) {
			if a[0] + (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]) > x {
				inside = !inside
			}
		}
	}
	return inside
}

reverse_contour :: proc(c: Contour, allocator := context.allocator) -> Contour {
	out := make(Contour, len(c), allocator)
	for i in 0 ..< len(c) {
		s := c[len(c) - 1 - i]
		rs := Seg{n = s.n}
		for k in 0 ..< s.n {
			rs.pts[k] = s.pts[s.n - 1 - k]
		}
		out[i] = rs
	}
	return out
}

orient_contours :: proc(cs: []Contour, outer_ccw: bool, allocator := context.allocator) -> [dynamic]Contour {
	polys := make([][dynamic]Pt, len(cs), context.temp_allocator)
	for c, i in cs {
		polys[i] = polygon_from_contour(c, context.temp_allocator)
	}
	out := make([dynamic]Contour, len(cs), allocator)
	for c, i in cs {
		if len(polys[i]) == 0 {
			out[i] = make(Contour, 0, allocator)
			continue
		}
		depth := 0
		for j in 0 ..< len(cs) {
			if i != j && len(polys[j]) > 0 && contains_point(polys[j][:], polys[i][0]) {
				depth += 1
			}
		}
		want_ccw := outer_ccw != ((depth % 2) != 0)
		is_ccw := poly_area(polys[i][:]) > 0
		if is_ccw != want_ccw {
			out[i] = reverse_contour(c, allocator)
		} else {
			cp := make(Contour, len(c), allocator)
			copy(cp[:], c[:])
			out[i] = cp
		}
	}
	return out
}

ease_vertices :: proc(c: Contour, allocator := context.allocator) -> Contour {
	n := len(c)
	trimmed := make([]Seg, n, context.temp_allocator)
	copy(trimmed, c[:])
	has_corner := make([]bool, n, context.temp_allocator)
	corners := make([]Seg, n, context.temp_allocator)
	for i in 0 ..< n {
		prev_i := (i + n - 1) % n
		incoming := c[prev_i]
		outgoing := c[i]
		if incoming.n != 2 || outgoing.n != 2 do continue
		v := outgoing.pts[0]
		ux, uy := incoming.pts[0][0] - v[0], incoming.pts[0][1] - v[1]
		vx, vy := outgoing.pts[1][0] - v[0], outgoing.pts[1][1] - v[1]
		a := math.hypot(ux, uy)
		b := math.hypot(vx, vy)
		if math.abs(ux * vy - uy * vx) < 1e-6 do continue
		inset := min(0.28, a / 3.0, b / 3.0)
		st := Pt{v[0] + ux * (inset / a), v[1] + uy * (inset / a)}
		en := Pt{v[0] + vx * (inset / b), v[1] + vy * (inset / b)}
		trimmed[prev_i].pts[1] = st
		trimmed[i].pts[0] = en
		has_corner[i] = true
		corners[i] = Seg{pts = {st, v, en, {}}, n = 3}
	}
	out := make(Contour, 0, n * 2, allocator)
	for i in 0 ..< n {
		if has_corner[i] do append(&out, corners[i])
		append(&out, trimmed[i])
	}
	return out
}

circle_contour :: proc(cx, cy, r: f64, allocator := context.allocator) -> Contour {
	k := 4.0 * (math.SQRT_TWO - 1.0) / 3.0 * r
	out := make(Contour, 4, allocator)
	out[0] = Seg{pts = {{cx + r, cy}, {cx + r, cy + k}, {cx + k, cy + r}, {cx, cy + r}}, n = 4}
	out[1] = Seg{pts = {{cx, cy + r}, {cx - k, cy + r}, {cx - r, cy + k}, {cx - r, cy}}, n = 4}
	out[2] = Seg{pts = {{cx - r, cy}, {cx - r, cy - k}, {cx - k, cy - r}, {cx, cy - r}}, n = 4}
	out[3] = Seg{pts = {{cx, cy - r}, {cx + k, cy - r}, {cx + r, cy - k}, {cx + r, cy}}, n = 4}
	return out
}

stem_center :: proc(stem: Contour) -> f64 {
	top: f64 = -1e30
	for s in stem {
		for k in 0 ..< s.n {
			if s.pts[k][1] > top do top = s.pts[k][1]
		}
	}
	lo, hi: f64 = 1e30, -1e30
	for s in stem {
		for k in 0 ..< s.n {
			if s.pts[k][1] == top {
				if s.pts[k][0] < lo do lo = s.pts[k][0]
				if s.pts[k][0] > hi do hi = s.pts[k][0]
			}
		}
	}
	return (lo + hi) * 0.5
}

// Segment-segment intersection (recursive de Casteljau bbox subdivision + exact line-line)
InterHit :: struct { t1, t2: f64 }

seg_flatness :: proc(s: Seg) -> f64 {
	if s.n <= 2 do return 0
	a := s.pts[0]
	b := s.pts[s.n - 1]
	dx, dy := b[0] - a[0], b[1] - a[1]
	len_ab := math.hypot(dx, dy)
	max_d := 0.0
	for k in 1 ..< s.n - 1 {
		p := s.pts[k]
		d := math.abs((p[0] - a[0]) * dy - (p[1] - a[1]) * dx) / len_ab if len_ab > 1e-12 else math.hypot(p[0] - a[0], p[1] - a[1])
		if d > max_d do max_d = d
	}
	return max_d
}

seg_intersections_rec :: proc(s1: Seg, a1, b1: f64, s2: Seg, a2, b2: f64, depth: int, hits: ^[dynamic]InterHit) {
	if len(hits) >= 24 do return
	l1x, l1y, r1x, r1y := seg_bbox(s1)
	l2x, l2y, r2x, r2y := seg_bbox(s2)
	eps := 1e-7
	if r1x < l2x - eps || r2x < l1x - eps || r1y < l2y - eps || r2y < l1y - eps do return

	f1 := seg_flatness(s1)
	f2 := seg_flatness(s2)
	if (s1.n == 2 || f1 < 1e-5) && (s2.n == 2 || f2 < 1e-5) {
		p := s1.pts[0]
		rx, ry := s1.pts[s1.n - 1][0] - p[0], s1.pts[s1.n - 1][1] - p[1]
		q := s2.pts[0]
		sx, sy := s2.pts[s2.n - 1][0] - q[0], s2.pts[s2.n - 1][1] - q[1]
		den := rx * sy - ry * sx
		if math.abs(den) < 1e-12 do return
		qpx, qpy := q[0] - p[0], q[1] - p[1]
		t := (qpx * sy - qpy * sx) / den
		u := (qpx * ry - qpy * rx) / den
		if t >= -1e-6 && t <= 1 + 1e-6 && u >= -1e-6 && u <= 1 + 1e-6 {
			append(hits, InterHit{a1 + clamp(t, 0, 1) * (b1 - a1), a2 + clamp(u, 0, 1) * (b2 - a2)})
		}
		return
	}

	if depth >= 18 {
		append(hits, InterHit{0.5 * (a1 + b1), 0.5 * (a2 + b2)})
		return
	}

	if f1 >= f2 && s1.n > 2 {
		m1 := 0.5 * (a1 + b1)
		l, r := seg_split(s1, 0.5)
		seg_intersections_rec(l, a1, m1, s2, a2, b2, depth + 1, hits)
		seg_intersections_rec(r, m1, b1, s2, a2, b2, depth + 1, hits)
	} else {
		m2 := 0.5 * (a2 + b2)
		l, r := seg_split(s2, 0.5)
		seg_intersections_rec(s1, a1, b1, l, a2, m2, depth + 1, hits)
		seg_intersections_rec(s1, a1, b1, r, m2, b2, depth + 1, hits)
	}
}

union_ops :: proc(a, b: []Op, allocator := context.allocator) -> [dynamic]Op {
	cs0 := orient_contours(contours_from_ops(a, context.temp_allocator)[:], true, context.temp_allocator)
	cs1 := orient_contours(contours_from_ops(b, context.temp_allocator)[:], true, context.temp_allocator)
	shapes := [2][]Contour{cs0[:], cs1[:]}
	polys: [2][dynamic][dynamic]Pt
	edges: [2][dynamic]Seg
	for k in 0 ..< 2 {
		polys[k] = make([dynamic][dynamic]Pt, 0, len(shapes[k]), context.temp_allocator)
		edges[k] = make([dynamic]Seg, 0, 32, context.temp_allocator)
		for c in shapes[k] {
			append(&polys[k], polygon_from_contour(c, context.temp_allocator))
			for s in c do append(&edges[k], s)
		}
	}
	cuts: [2][][dynamic]f64
	for k in 0 ..< 2 {
		cuts[k] = make([][dynamic]f64, len(edges[k]), context.temp_allocator)
		for i in 0 ..< len(edges[k]) {
			cuts[k][i] = make([dynamic]f64, 0, 4, context.temp_allocator)
		}
	}

	hits := make([dynamic]InterHit, 0, 8, context.temp_allocator)
	for s, i in edges[0] {
		for t, j in edges[1] {
			clear(&hits)
			seg_intersections_rec(s, 0, 1, t, 0, 1, 0, &hits)
			for h in hits {
				if h.t1 > 1e-6 && h.t1 < 1 - 1e-6 {
					append(&cuts[0][i], math.round(h.t1 * 1e7) / 1e7)
				}
				if h.t2 > 1e-6 && h.t2 < 1 - 1e-6 {
					append(&cuts[1][j], math.round(h.t2 * 1e7) / 1e7)
				}
			}
		}
	}

	keep := make([dynamic]Seg, 0, 64, context.temp_allocator)
	for k in 0 ..< 2 {
		other := 1 - k
		for s, idx in edges[k] {
			ts := cuts[k][idx][:]
			slice.sort(ts)
			// Dedupe close t values
			uniq := make([dynamic]f64, 0, len(ts), context.temp_allocator)
			for tv in ts {
				if len(uniq) == 0 || tv - uniq[len(uniq) - 1] > 1e-5 {
					append(&uniq, tv)
				}
			}
			pieces := seg_split_multi(s, uniq[:], context.temp_allocator)
			for piece in pieces {
				// Skip degenerate zero-length pieces
				if math.hypot(piece.pts[piece.n - 1][0] - piece.pts[0][0], piece.pts[piece.n - 1][1] - piece.pts[0][1]) < 1e-6 && piece.n == 2 {
					continue
				}
				mid := seg_eval(piece, 0.5)
				parity := 0
				for poly in polys[other] {
					if contains_point(poly[:], mid) do parity += 1
				}
				if (parity % 2) == 0 {
					append(&keep, piece)
				}
			}
		}
	}

	dist :: proc(p, q: Pt) -> f64 { return math.hypot(p[0] - q[0], p[1] - q[1]) }

	out_cs := make([dynamic]Contour, 0, 8, context.temp_allocator)
	for len(keep) > 0 {
		chain := make(Contour, 0, 16, context.temp_allocator)
		append(&chain, pop(&keep))
		for dist(chain[len(chain) - 1].pts[chain[len(chain) - 1].n - 1], chain[0].pts[0]) > 0.015 {
			if len(keep) == 0 do break
			tail := chain[len(chain) - 1].pts[chain[len(chain) - 1].n - 1]
			best_i := -1
			best_d: f64 = 1e30
			for s, i in keep {
				d := dist(tail, s.pts[0])
				if d < best_d {
					best_d = d
					best_i = i
				}
			}
			if best_i < 0 || best_d > 0.08 do break
			seg := keep[best_i]
			ordered_remove(&keep, best_i)
			seg.pts[0] = tail
			append(&chain, seg)
		}
		if len(chain) > 0 {
			last_idx := len(chain) - 1
			chain[last_idx].pts[chain[last_idx].n - 1] = chain[0].pts[0]
			append(&out_cs, chain)
		}
	}
	return ops_from_contours(out_cs[:], allocator)
}
