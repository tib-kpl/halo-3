package navmesh

// Stock scenario placements in Halo coordinates, including default model poses.

import "core:encoding/endian"
import "core:fmt"
import "core:math"
import "core:strings"

ObjClass :: struct {
	kind:   string,
	offset: int,
	stride: int,
	has_mp: bool,
	mp_off: int,
}

OBJECT_CLASSES := [?]ObjClass{
	{"scenery", 0xBC, 0xB4, true, 0x80},
	{"vehicle", 0xEC, 0xA8, true, 0x74},
	{"equipment", 0x104, 0x8C, true, 0x58},
	{"weapon", 0x11C, 0xA8, true, 0x74},
	{"machine", 0x140, 0x70, false, 0},
	{"crate", 0x5E8, 0xB0, true, 0x7C},
}

Frame :: struct {
	axes:   [3]Vec3,
	origin: Vec3,
}

identity_frame :: proc() -> Frame {
	return Frame{
		axes = {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}},
		origin = {0, 0, 0},
	}
}

vdot :: proc(a, b: Vec3) -> f64 { return a[0]*b[0] + a[1]*b[1] + a[2]*b[2] }
vcross :: proc(a, b: Vec3) -> Vec3 { return {a[1]*b[2] - a[2]*b[1], a[2]*b[0] - a[0]*b[2], a[0]*b[1] - a[1]*b[0]} }
vscale :: proc(v: Vec3, k: f64) -> Vec3 { return {v[0]*k, v[1]*k, v[2]*k} }
vadd :: proc(a, b: Vec3) -> Vec3 { return {a[0]+b[0], a[1]+b[1], a[2]+b[2]} }
vsub :: proc(a, b: Vec3) -> Vec3 { return {a[0]-b[0], a[1]-b[1], a[2]-b[2]} }
vdist :: proc(a, b: Vec3) -> f64 { d := vsub(a, b); return math.sqrt(vdot(d, d)) }
vunit :: proc(v: Vec3) -> Vec3 { return vscale(v, 1.0 / max(math.sqrt(vdot(v, v)), 1e-12)) }

frame_vector :: proc(f: Frame, v: Vec3) -> Vec3 {
	a, b, c := f.axes[0], f.axes[1], f.axes[2]
	return {
		a[0]*v[0] + b[0]*v[1] + c[0]*v[2],
		a[1]*v[0] + b[1]*v[1] + c[1]*v[2],
		a[2]*v[0] + b[2]*v[1] + c[2]*v[2],
	}
}

frame_point :: proc(f: Frame, p: Vec3) -> Vec3 {
	return vadd(frame_vector(f, p), f.origin)
}

frame_compose :: proc(a, b: Frame) -> Frame {
	return Frame{
		axes = {frame_vector(a, b.axes[0]), frame_vector(a, b.axes[1]), frame_vector(a, b.axes[2])},
		origin = frame_point(a, b.origin),
	}
}

rotation_from_quat :: proc(q: [4]f64) -> [3]Vec3 {
	x, y, z, w := q[0], q[1], q[2], q[3]
	dq := x*x + y*y + z*z + w*w
	k := 2.0 / dq if dq > 1e-8 else 0.0
	return {
		{1 - k*(y*y + z*z), k*(x*y + w*z), k*(x*z - w*y)},
		{k*(x*y - w*z), 1 - k*(x*x + z*z), k*(y*z + w*x)},
		{k*(x*z + w*y), k*(y*z - w*x), 1 - k*(x*x + y*y)},
	}
}

world_frame :: proc(c: ^Cache, p: int) -> Frame {
	ang := cache_xyz(c, p + 20)
	yaw, pitch, roll := ang[0], ang[1], ang[2]
	a, b, co := math.cos(yaw), math.cos(pitch), math.cos(roll)
	d, e, f := math.sin(yaw), math.sin(pitch), math.sin(roll)
	axes := [3]Vec3{
		{b*a, -f*e*a + co*d, co*e*a + f*d},
		{-b*d, f*e*d + co*a, -co*e*d + f*a},
		{-e, -f*b, co*b},
	}
	s := f64(cache_f32(c, p + 32))
	if s <= 0 do s = 1.0
	mirror := (cache_u16(c, p + 0x30) & 1) != 0
	return Frame{
		axes = {
			vscale(axes[0], s),
			vscale(axes[1], -s if mirror else s),
			vscale(axes[2], s),
		},
		origin = cache_xyz(c, p + 8),
	}
}

NodeOverride :: struct {
	has_q:   bool,
	q:       [4]f64,
	has_pos: bool,
	pos:     Vec3,
}

node_frames :: proc(c: ^Cache, nodes: []int, pose: map[int]NodeOverride = nil, allocator := context.temp_allocator) -> []Frame {
	res := make([]Frame, len(nodes), allocator)
	for n, i in nodes {
		ov, has_ov := pose[i]
		q: [4]f64
		if has_ov && ov.has_q {
			q = ov.q
		} else {
			q = {f64(cache_f32(c, n + 0x18)), f64(cache_f32(c, n + 0x1C)), f64(cache_f32(c, n + 0x20)), f64(cache_f32(c, n + 0x24))}
		}
		pos := ov.pos if (has_ov && ov.has_pos) else cache_xyz(c, n + 0xC)
		fr := Frame{axes = rotation_from_quat(q), origin = pos}
		parent := int(cache_i16(c, n + 4))
		res[i] = frame_compose(res[parent], fr) if parent >= 0 else fr
	}
	return res
}

PlacedObj :: struct {
	kind:      string,
	placement: int,
	index:     int,
	tag:       Tag,
	mp_type:   u8,
	mp_flags:  u16,
	has_mp:    bool,
	mp:        int,
}

scenario_objects :: proc(c: ^Cache, allocator := context.temp_allocator) -> ([]PlacedObj, string) {
	scnrs := cache_group(c, "scnr", context.temp_allocator)
	if len(scnrs) == 0 do return nil, "missing scnr tag"
	s := scnrs[0].offset
	out := make([dynamic]PlacedObj, 0, 256, allocator)

	for cls in OBJECT_CLASSES {
		pal_offs, perr := cache_block(c, s + cls.offset + 12, 0x30, context.temp_allocator)
		if perr != "" do return nil, perr
		pl_offs, lerr := cache_block(c, s + cls.offset, cls.stride, context.temp_allocator)
		if lerr != "" do return nil, lerr
		for p, slot in pl_offs {
			idx := int(cache_i16(c, p))
			if idx < 0 || (cache_u32(c, p + 4) & 0x41) != 0 do continue
			if idx >= len(pal_offs) do continue
			tag, ok_t := cache_ref(c, pal_offs[idx])
			if !ok_t do continue
			props, _ := cache_block(c, tag.offset + 0xEC, 0xC4, context.temp_allocator)
			mp_t := c.data[props[0] + 2] if len(props) > 0 else 0
			mp_f := cache_u16(c, props[0] + 4) if len(props) > 0 else 0
			append(&out, PlacedObj{
				kind = cls.kind,
				placement = p,
				index = slot,
				tag = tag,
				mp_type = mp_t,
				mp_flags = mp_f,
				has_mp = cls.has_mp,
				mp = p + cls.mp_off if cls.has_mp else 0,
			})
		}
	}
	return out[:], ""
}

model_variants :: proc(c: ^Cache, model: int, variant_id: u32, allocator := context.temp_allocator) -> map[u32]u32 {
	out := make(map[u32]u32, 8, allocator)
	vars, err := cache_block(c, model + 0x64, 0x38, context.temp_allocator)
	if err != "" do return out
	match := -1
	for p in vars {
		if cache_u32(c, p) == variant_id { match = p; break }
	}
	if match >= 0 {
		regs, _ := cache_block(c, match + 0x14, 0x18, context.temp_allocator)
		for r in regs {
			choices, _ := cache_block(c, r + 8, 0x24, context.temp_allocator)
			if len(choices) > 0 do out[cache_u32(c, r)] = cache_u32(c, choices[0])
		}
	}
	return out
}

scenario_pose :: proc(c: ^Cache, p: int, node_count: int, allocator := context.temp_allocator) -> map[int]NodeOverride {
	pose := make(map[int]NodeOverride, node_count, allocator)
	recs, err := cache_block(c, p + 0x24, 0x1C, context.temp_allocator)
	if err != "" || len(recs) == 0 || int(cache_i16(c, recs[0])) != node_count do return pose
	data := recs[0]
	f_offs, _ := cache_block(c, data + 4, 1, context.temp_allocator)
	v_offs, _ := cache_block(c, data + 0x10, 2, context.temp_allocator)
	flags := make([]u8, len(f_offs), context.temp_allocator)
	for fo, i in f_offs do flags[i] = c.data[fo]
	vi := 0
	for i in 0 ..< node_count {
		ov: NodeOverride
		if (i / 8) < len(flags) && (flags[i / 8] & (1 << uint(i % 8))) != 0 {
			ov.has_q = true
			for k in 0 ..< 4 {
				ov.q[k] = f64(cache_i16(c, v_offs[vi])) / 32767.0
				vi += 1
			}
		}
		j := i + node_count
		if (j / 8) < len(flags) && (flags[j / 8] & (1 << uint(j % 8))) != 0 {
			ov.has_pos = true
			for k in 0 ..< 3 {
				ov.pos[k] = 15.0 * f64(cache_i16(c, v_offs[vi])) / 32767.0
				vi += 1
			}
		}
		pose[i] = ov
	}
	return pose
}

TransKey :: struct {
	node:  int,
	delta: Vec3,
}

final_translation_keys :: proc(data: []u8, node_count: int, compressed_size: int, allocator := context.temp_allocator) -> ([]TransKey, string) {
	ch_off, _ := endian.get_u32(data[0x0C:0x10], .Big)
	val_off, _ := endian.get_u32(data[0x24:0x28], .Big)
	mask, _ := endian.get_u32(data[compressed_size + 4 : compressed_size + 8], .Big)
	out := make([dynamic]TransKey, 0, node_count, allocator)
	channel := 0
	for i in 0 ..< node_count {
		if (mask & (1 << uint(i))) != 0 {
			info, _ := endian.get_u32(data[int(ch_off) + channel * 4 : int(ch_off) + channel * 4 + 4], .Big)
			first := int(info >> 12)
			count := int(info & 0xFFF)
			if count == 0 do return nil, "empty device translation channel"
			vo := int(val_off) + (first + count - 1) * 12
			x, _ := endian.get_f32(data[vo : vo + 4], .Big)
			y, _ := endian.get_f32(data[vo + 4 : vo + 8], .Big)
			z, _ := endian.get_f32(data[vo + 8 : vo + 12], .Big)
			append(&out, TransKey{i, {f64(x), f64(y), f64(z)}})
			channel += 1
		}
	}
	return out[:], ""
}

open_device_pose :: proc(c: ^Cache, obj: PlacedObj, model: int, nodes: []int, pose: ^map[int]NodeOverride) -> string {
	if obj.kind != "machine" do return ""
	scnrs := cache_group(c, "scnr", context.temp_allocator)
	s := scnrs[0].offset
	groups, _ := cache_block(c, s + 0x134, 0x28, context.temp_allocator)
	p := obj.placement
	grp := int(cache_i16(c, p + 0x56))
	val := f64(cache_f32(c, groups[grp] + 0x20)) if grp >= 0 else (1.0 if (cache_u32(c, p + 0x58) & 1) != 0 else 0.0)
	if (cache_u32(c, p + 0x58) & 8) != 0 do val = 1.0 - val
	if val == 0 do return ""
	graph, ok_g := cache_ref(c, model + 0x20)
	if !ok_g do return ""
	anims, _ := cache_block(c, graph.offset + 0x50, 0x88, context.temp_allocator)
	anim := -1
	for a in anims {
		if cache_sid(c, cache_u32(c, a)) == "device:position" { anim = a; break }
	}
	if anim < 0 do return ""
	if val != 1.0 || c.data[anim + 0x12] != 1 do return "unsupported initial device position animation"

	rgroups, _ := cache_block(c, graph.offset + 0xF8, 12, context.temp_allocator)
	rgrp := rgroups[cache_i16(c, anim + 0x28)]
	res, rerr := resource_open(c, graph, cache_u32(c, rgrp + 4))
	if rerr != "" do return rerr
	defer resource_destroy(&res)

	members, merr := resource_block(&res, res.root, 0x30, context.temp_allocator)
	if merr != "" do return merr
	member := members[cache_i16(c, anim + 0x2A)]
	ptr := res.fixups[u32(member + 0x28)]
	span := res.arenas[ptr >> 29]
	off := int(ptr & RESOURCE_MASK)
	size := int(resource_u32(&res, member + 0x1C))
	if size > span.size - off do return "truncated device position animation"
	data := res.data[span.start + off : span.start + off + size]
	static_flags := res.data[member + 0xC]
	anim_flags := res.data[member + 0xD]
	static_size := int(read_be_i16(res.data[:], member + 0x12))
	comp_size := int(resource_u32(&res, member + 0x18))
	if static_size != 0 || static_flags != 0 || anim_flags != 12 || len(nodes) > 32 || data[0] != 6 || data[1] != 0 || data[3] != 0 {
		return "unsupported device position codec or channel mask"
	}
	keys, kerr := final_translation_keys(data, len(nodes), comp_size, context.temp_allocator)
	if kerr != "" do return kerr
	for k in keys {
		ov := pose^[k.node]
		base_pos := ov.pos if ov.has_pos else cache_xyz(c, nodes[k.node] + 12)
		ov.has_pos = true
		ov.pos = vadd(base_pos, k.delta)
		pose^[k.node] = ov
	}
	return ""
}

collision_model_tris :: proc(c: ^Cache, coll, model: int, obj: PlacedObj, out: ^[dynamic]Tri) -> string {
	render, ok_r := cache_ref(c, model)
	nodes: []int
	if ok_r { nodes, _ = cache_block(c, render.offset + 0x30, 0x60, context.temp_allocator) } else { nodes, _ = cache_block(c, model + 0xAC, 0x5C, context.temp_allocator) }
	pose := scenario_pose(c, obj.placement, len(nodes), context.temp_allocator)
	if oerr := open_device_pose(c, obj, model, nodes, &pose); oerr != "" do return oerr
	frames := node_frames(c, nodes, pose, context.temp_allocator)
	variant_id: u32 = 0
	if obj.kind == "scenery" || obj.kind == "crate" || obj.kind == "vehicle" {
		variant_id = cache_u32(c, obj.placement + 0x54)
	}
	if variant_id == 0 do variant_id = cache_u32(c, obj.tag.offset + 0x30)
	choices := model_variants(c, model, variant_id, context.temp_allocator)
	regs, _ := cache_block(c, coll + 0x20, 16, context.temp_allocator)
	tmp_tris := make([dynamic]Tri, 0, 64, context.temp_allocator)
	for reg in regs {
		perms, _ := cache_block(c, reg + 4, 40, context.temp_allocator)
		if len(perms) == 0 do continue
		perm := perms[0]
		if sel, has_s := choices[cache_u32(c, reg)]; has_s {
			for pp in perms {
				if cache_u32(c, pp) == sel { perm = pp; break }
			}
		}
		bsps, _ := cache_block(c, perm + 4, 100, context.temp_allocator)
		for b in bsps {
			node := int(cache_i16(c, b))
			fr := frames[node] if (node >= 0 && node < len(frames)) else identity_frame()
			clear(&tmp_tris)
			if terr := collision_triangles(c, b + 4, &tmp_tris); terr != "" do return terr
			for tri in tmp_tris {
				append(out, Tri{frame_point(fr, tri[0]), frame_point(fr, tri[1]), frame_point(fr, tri[2])})
			}
		}
	}
	return ""
}

box_triangles :: proc(fr: Frame, extent: Vec3, out: ^[dynamic]Tri) {
	quad_uv := [4][2]f64{{-1, -1}, {1, -1}, {1, 1}, {-1, 1}}
	for axis in 0 ..< 3 {
		u := (axis + 1) % 3
		v := (axis + 2) % 3
		for side in ([2]f64{-1, 1}) {
			corners: [4]Vec3
			for ab, ci in quad_uv {
				p := extent
				p[axis] *= side
				p[u] *= ab[0] * side
				p[v] *= ab[1]
				corners[ci] = frame_point(fr, p)
			}
			append(out, Tri{corners[0], corners[1], corners[2]})
			append(out, Tri{corners[0], corners[2], corners[3]})
		}
	}
}

model_is_invisible :: proc(c: ^Cache, model: int) -> bool {
	render, ok_r := cache_ref(c, model)
	if !ok_r do return false
	mats, _ := cache_block(c, render.offset + 0x48, 36, context.temp_allocator)
	if len(mats) == 0 do return false
	for m in mats {
		tag, ok_t := cache_ref(c, m)
		if !ok_t do return false
		n := tag.name
		if sep := strings.last_index_byte(n, '\\'); sep >= 0 do n = n[sep + 1:]
		if !strings.contains(n, "invisible") do return false
	}
	return true
}

mobile_platform_parent_names :: proc(c: ^Cache, allocator := context.temp_allocator) -> map[int]bool {
	out := make(map[int]bool, 8, allocator)
	stock, err := scenario_objects(c, context.temp_allocator)
	if err != "" do return out
	parents := make(map[int]bool, 8, context.temp_allocator)
	for o in stock {
		if o.has_mp && o.mp_type >= 12 {
			p := int(cache_i16(c, o.mp + 0x16))
			if p != -1 do parents[p] = true
		}
	}
	for o in stock {
		if o.kind == "vehicle" {
			nm := int(cache_i16(c, o.placement + 2))
			if parents[nm] do out[nm] = true
		}
	}
	return out
}

fixed_boxes :: proc(c: ^Cache, model, physics: int, out: ^[dynamic]Tri) {
	boxes, _ := cache_block(c, physics + 0x94, 0xB0, context.temp_allocator)
	render, ok_r := cache_ref(c, model)
	frames: []Frame
	if ok_r {
		nodes, _ := cache_block(c, render.offset + 0x30, 0x60, context.temp_allocator)
		frames = node_frames(c, nodes, nil, context.temp_allocator)
	}
	bodies, _ := cache_block(c, physics + 0x58, 0xB0, context.temp_allocator)
	for body in bodies {
		if cache_i16(c, body + 0x1A) != 5 || cache_i16(c, body + 0x58) != 2 do continue
		bidx := int(cache_i16(c, body + 0x5A))
		if bidx < 0 || bidx >= len(boxes) do continue
		box := boxes[bidx]
		if c.data[box + 0x1E] != 255 do continue
		local := Frame{
			axes = {cache_xyz(c, box + 0x70), cache_xyz(c, box + 0x80), cache_xyz(c, box + 0x90)},
			origin = cache_xyz(c, box + 0xA0),
		}
		node := int(cache_i16(c, body))
		fr := frame_compose(frames[node], local) if (node >= 0 && node < len(frames)) else local
		box_triangles(fr, cache_xyz(c, box + 0x40), out)
	}
}

placed_geometry :: proc(c: ^Cache, blockers: bool, out: ^[dynamic]Tri) -> string {
	stock, err := scenario_objects(c, context.temp_allocator)
	if err != "" do return err
	local_tris := make([dynamic]Tri, 0, 128, context.temp_allocator)

	for obj in stock {
		if obj.kind != "crate" && obj.kind != "scenery" && obj.kind != "machine" do continue
		if (obj.mp_flags & 1) != 0 || obj.mp_type >= 12 do continue
		model, ok_m := cache_ref(c, obj.tag.offset + 0x34)
		if !ok_m do continue
		coll, ok_c := cache_ref(c, model.offset + 16)
		boundary_crate := (obj.kind == "crate" && !ok_c && model_is_invisible(c, model.offset))
		if boundary_crate != blockers do continue

		ph, ok_p := cache_ref(c, model.offset + 0x30)
		if ok_p {
			bodies, _ := cache_block(c, ph.offset + 0x58, 0xB0, context.temp_allocator)
			if len(bodies) > 0 {
				all_phantom := true
				for b in bodies {
					if cache_i16(c, b + 0x58) != 6 { all_phantom = false; break }
				}
				if all_phantom do continue
			}
		}

		fr := world_frame(c, obj.placement)
		mirrored := (cache_u16(c, obj.placement + 0x30) & 1) != 0
		clear(&local_tris)
		if ok_c {
			if cerr := collision_model_tris(c, coll.offset, model.offset, obj, &local_tris); cerr != "" do return cerr
		} else {
			if !ok_p do continue
			fixed_boxes(c, model.offset, ph.offset, &local_tris)
		}
		for tri in local_tris {
			a, b, cv := frame_point(fr, tri[0]), frame_point(fr, tri[1]), frame_point(fr, tri[2])
			if mirrored do append(out, Tri{cv, b, a})
			else do append(out, Tri{a, b, cv})
		}
	}
	return ""
}

MobilePlatform :: struct {
	basename: string,
	tris:     [dynamic]Tri,
}

mobile_platforms :: proc(c: ^Cache, allocator := context.allocator) -> ([dynamic]MobilePlatform, string) {
	out := make([dynamic]MobilePlatform, 0, 4, allocator)
	stock, err := scenario_objects(c, context.temp_allocator)
	if err != "" do return out, err
	parents := make(map[int]bool, 8, context.temp_allocator)
	for o in stock {
		p := int(cache_i16(c, o.placement + 4))
		if p != -1 do parents[p] = true
	}
	seen := make(map[string]bool, 8, context.temp_allocator)
	tmp_tris := make([dynamic]Tri, 0, 128, context.temp_allocator)

	for obj in stock {
		if obj.kind != "vehicle" do continue
		is_deck := parents[int(cache_i16(c, obj.placement + 2))]
		bname := obj.tag.name
		if sep := strings.last_index_any(bname, "\\/"); sep >= 0 do bname = bname[sep + 1:]
		if !is_deck && bname != "behemoth" && bname != "elephant" do continue
		if seen[bname] do continue
		model, ok_m := cache_ref(c, obj.tag.offset + 0x34)
		if !ok_m do continue
		coll, ok_c := cache_ref(c, model.offset + 16)
		if !ok_c do continue
		render, ok_r := cache_ref(c, model.offset)
		nodes: []int
		if ok_r { nodes, _ = cache_block(c, render.offset + 0x30, 0x60, context.temp_allocator) } else { nodes, _ = cache_block(c, model.offset + 0xAC, 0x5C, context.temp_allocator) }
		frames := node_frames(c, nodes, nil, context.temp_allocator)
		choices := model_variants(c, model.offset, cache_u32(c, obj.tag.offset + 0x30), context.temp_allocator)
		tris := make([dynamic]Tri, 0, 512, allocator)
		regs, _ := cache_block(c, coll.offset + 0x20, 16, context.temp_allocator)
		for reg in regs {
			perms, _ := cache_block(c, reg + 4, 40, context.temp_allocator)
			if len(perms) == 0 do continue
			perm := perms[0]
			if sel, has_s := choices[cache_u32(c, reg)]; has_s {
				for pp in perms { if cache_u32(c, pp) == sel { perm = pp; break } }
			}
			bsps, _ := cache_block(c, perm + 4, 100, context.temp_allocator)
			for b in bsps {
				node := int(cache_i16(c, b))
				fr := frames[node] if (node >= 0 && node < len(frames)) else identity_frame()
				clear(&tmp_tris)
				if terr := collision_triangles(c, b + 4, &tmp_tris); terr != "" do return out, terr
				for tri in tmp_tris {
					append(&tris, Tri{frame_point(fr, tri[0]), frame_point(fr, tri[1]), frame_point(fr, tri[2])})
				}
			}
		}
		if len(tris) > 0 {
			seen[bname] = true
			append(&out, MobilePlatform{basename = strings.clone(bname, allocator), tris = tris})
		} else {
			delete(tris)
		}
	}
	return out, ""
}

mobile_giant_platforms :: proc(c: ^Cache, allocator := context.allocator) -> ([dynamic]MobilePlatform, string) {
	out := make([dynamic]MobilePlatform, 0, 4, allocator)
	seen := make(map[string]bool, 8, context.temp_allocator)
	tmp_tris := make([dynamic]Tri, 0, 128, context.temp_allocator)
	for tag in c.tags {
		if !tag.valid || tag.group != "gint" do continue
		bname := tag.name
		if sep := strings.last_index_any(bname, "\\/"); sep >= 0 do bname = bname[sep + 1:]
		if seen[bname] do continue
		model, ok_m := cache_ref(c, tag.offset + 0x34)
		if !ok_m do continue
		coll, ok_c := cache_ref(c, model.offset + 16)
		if !ok_c do continue
		render, ok_r := cache_ref(c, model.offset)
		nodes: []int
		if ok_r { nodes, _ = cache_block(c, render.offset + 0x30, 0x60, context.temp_allocator) } else { nodes, _ = cache_block(c, model.offset + 0xAC, 0x5C, context.temp_allocator) }
		frames := node_frames(c, nodes, nil, context.temp_allocator)
		if len(frames) == 0 do continue
		root_origin := frames[0].origin
		tris := make([dynamic]Tri, 0, 512, allocator)
		regs, _ := cache_block(c, coll.offset + 0x20, 16, context.temp_allocator)
		for reg in regs {
			perms, _ := cache_block(c, reg + 4, 40, context.temp_allocator)
			if len(perms) == 0 do continue
			bsps, _ := cache_block(c, perms[0] + 4, 100, context.temp_allocator)
			for b in bsps {
				node := int(cache_i16(c, b))
				if node > 12 do continue
				fr := frames[node] if (node >= 0 && node < len(frames)) else identity_frame()
				clear(&tmp_tris)
				if terr := collision_triangles(c, b + 4, &tmp_tris); terr != "" do return out, terr
				for tri in tmp_tris {
					append(&tris, Tri{vsub(frame_point(fr, tri[0]), root_origin), vsub(frame_point(fr, tri[1]), root_origin), vsub(frame_point(fr, tri[2]), root_origin)})
				}
			}
		}
		if len(tris) > 0 {
			seen[bname] = true
			append(&out, MobilePlatform{basename = strings.clone(bname, allocator), tris = tris})
		} else {
			delete(tris)
		}
	}
	return out, ""
}
