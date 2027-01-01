package navmesh

// Read multiplayer markers, kill triggers and character/launcher physics from H3 tags.

import "core:fmt"
import "core:math"
import "core:strings"

PhysicsProfile :: struct {
	height, crouch, radius, slope, jump_velocity, speed, air_acceleration, gravity, step: f64,
}

TriggerBox :: [4]Vec3 // position, forward, up, extents

TurretHazard :: struct {
	box:     TriggerBox,
	origin:  Vec3,
	minimum: f64,
}

Marker :: struct {
	kind: string,
	pos:  Vec3,
	name: string,
}

TeleportPair :: struct {
	src: Vec3,
	dst: Vec3,
}

LaunchSeg :: struct {
	start:      Vec3,
	exit_point: Vec3,
	velocity:   Vec3,
	trace:      [dynamic]Vec3,
}

LaunchEntry :: struct {
	primary:    LaunchSeg,
	alternates: [dynamic]LaunchSeg,
	name:       string,
}

SceneData :: struct {
	physics:      PhysicsProfile,
	markers:      [dynamic]Marker,
	teleports:    [dynamic]TeleportPair,
	launches:     [dynamic]LaunchEntry,
	kill_boxes:   [dynamic]TriggerBox,
	safe_boxes:   [dynamic]TriggerBox,
	hazard_boxes: [dynamic]TurretHazard,
}

scenario_physics :: proc(c: ^Cache) -> (PhysicsProfile, string) {
	matgs := cache_group(c, "matg", context.temp_allocator)
	if len(matgs) == 0 do return {}, "missing matg tag"
	g := matgs[0].offset
	reps, _ := cache_block(c, g + 0x164, 0x54, context.temp_allocator)
	biped := -1
	for p in reps {
		if t, ok := cache_ref(c, p + 0x20); ok {
			n := t.name
			if sep := strings.last_index_byte(n, '\\'); sep >= 0 do n = n[sep + 1:]
			if n == "mp_masterchief" { biped = t.offset; break }
		}
	}
	if biped < 0 do return {}, "missing mp_masterchief biped"
	infos, _ := cache_block(c, g + 0x158, 0xC0, context.temp_allocator)
	if len(infos) == 0 do return {}, "missing player_information block"
	info := infos[0]
	return PhysicsProfile{
		height = f64(cache_f32(c, biped + 0x390)),
		crouch = f64(cache_f32(c, biped + 0x394)),
		radius = f64(cache_f32(c, biped + 0x398)),
		slope = f64(cache_f32(c, biped + 0x3D0)) * (180.0 / math.PI),
		jump_velocity = f64(cache_f32(c, biped + 0x318)),
		speed = f64(cache_f32(c, info + 4)),
		air_acceleration = f64(cache_f32(c, info + 0x24)),
		gravity = 4.1712594,
		step = 0.18,
	}, ""
}

trigger_box :: proc(c: ^Cache, field: int) -> (TriggerBox, string) {
	if cache_i16(c, field + 4) != -1 do return {}, "attached trigger requires the live object transform"
	return TriggerBox{cache_xyz(c, field + 36), cache_xyz(c, field + 12), cache_xyz(c, field + 24), cache_xyz(c, field + 48)}, ""
}

trigger_boxes :: proc(c: ^Cache, scenario, index_field: int, out: ^[dynamic]TriggerBox) -> string {
	vols, _ := cache_block(c, scenario + 0x260, 68, context.temp_allocator)
	idxs, _ := cache_block(c, scenario + index_field, 2, context.temp_allocator)
	for entry in idxs {
		idx := int(cache_i16(c, entry))
		if idx != -1 {
			tb, err := trigger_box(c, vols[idx])
			if err != "" do return err
			append(out, tb)
		}
	}
	return ""
}

marker_frames :: proc(c: ^Cache, render: int, allocator := context.temp_allocator) -> (map[u32]Frame, []Frame) {
	nodes, _ := cache_block(c, render + 0x30, 0x60, context.temp_allocator)
	frames := node_frames(c, nodes, nil, allocator)
	markers := make(map[u32]Frame, 16, allocator)
	groups, _ := cache_block(c, render + 0x3C, 16, context.temp_allocator)
	for grp in groups {
		recs, _ := cache_block(c, grp + 4, 36, context.temp_allocator)
		if len(recs) > 0 {
			p := recs[0]
			node := int(c.data[p + 2])
			q := [4]f64{f64(cache_f32(c, p + 0x10)), f64(cache_f32(c, p + 0x14)), f64(cache_f32(c, p + 0x18)), f64(cache_f32(c, p + 0x1C))}
			local := Frame{axes = rotation_from_quat(q), origin = cache_xyz(c, p + 4)}
			markers[cache_u32(c, grp)] = frame_compose(frames[node], local) if node < len(frames) else local
		}
	}
	return markers, frames
}

turret_hazards :: proc(c: ^Cache, scenario: int, out: ^[dynamic]TurretHazard) -> string {
	syntax, _ := cache_block(c, scenario + 0x4A4, 24, context.temp_allocator)
	scripts, _ := cache_block(c, scenario + 0x3F4, 0x34, context.temp_allocator)
	names, _ := cache_block(c, scenario + 0xB0, 36, context.temp_allocator)
	plcs, _ := cache_block(c, scenario + 0xEC, 0xA8, context.temp_allocator)
	pal, _ := cache_block(c, scenario + 0xF8, 0x30, context.temp_allocator)
	vols, _ := cache_block(c, scenario + 0x260, 68, context.temp_allocator)

	pending := make([dynamic]u32, 0, 16, context.temp_allocator)
	for s in scripts {
		if cache_i16(c, s + 32) == 0 do append(&pending, cache_u32(c, s + 36))
	}
	visited := make(map[u32]bool, 64, context.temp_allocator)
	for len(pending) > 0 {
		handle := pop(&pending)
		if handle == 0xFFFFFFFF || visited[handle] do continue
		visited[handle] = true
		expr := syntax[int(handle & 0xFFFF)]
		if cache_u16(c, expr + 6) != 8 do continue
		fn := syntax[int(cache_u16(c, expr + 18))]
		opcode := cache_u16(c, fn + 2)
		if opcode != 0 && opcode != 0x3B9 do continue

		args := make([dynamic]u32, 0, 8, context.temp_allocator)
		ref := cache_u32(c, fn + 8)
		for ref != 0xFFFFFFFF {
			for prev in args {
				if prev == ref do return "cycle in startup script arguments"
			}
			append(&args, ref)
			ref = cache_u32(c, syntax[int(ref & 0xFFFF)] + 8)
		}
		if opcode == 0 {
			for i := len(args) - 1; i >= 0; i -= 1 do append(&pending, args[i])
			continue
		}
		if len(args) != 5 do continue
		obj := syntax[int(args[0] & 0xFFFF)]
		vol := syntax[int(args[1] & 0xFFFF)]
		dist := syntax[int(args[2] & 0xFFFF)]
		if cache_u16(c, obj + 6) != 9 || cache_u16(c, vol + 6) != 9 || cache_u16(c, dist + 6) != 9 do continue
		nm := names[int(cache_u16(c, obj + 16))]
		if cache_i16(c, nm + 32) != 1 || cache_i16(c, vol + 16) < 0 do continue
		veh := plcs[int(cache_u16(c, nm + 34))]
		tag, ok_t := cache_ref(c, pal[int(cache_u16(c, veh))])
		if !ok_t do continue

		armed := false
		wslots, _ := cache_block(c, tag.offset + 0x294, 16, context.temp_allocator)
		for slot in wslots {
			if weap, ok_w := cache_ref(c, slot); ok_w {
				barrels, _ := cache_block(c, weap.offset + 0x45C, 0x134, context.temp_allocator)
				for b in barrels {
					if _, ok_p := cache_ref(c, b + 0x98); ok_p { armed = true; break }
				}
			}
			if armed do break
		}
		if !armed do continue

		model, _ := cache_ref(c, tag.offset + 0x34)
		render, ok_r := cache_ref(c, model.offset)
		marker := identity_frame()
		if ok_r {
			mframes, _ := marker_frames(c, render.offset, context.temp_allocator)
			for sid in ([3]u32{972, 177, 0xCA}) {
				if f, ok := mframes[sid]; ok { marker = f; break }
			}
		}
		origin := frame_point(world_frame(c, veh), marker.origin)
		tb, terr := trigger_box(c, vols[int(cache_u16(c, vol + 16))])
		if terr != "" do return terr
		append(out, TurretHazard{tb, origin, max(0.0, f64(cache_f32(c, dist + 16)))})
	}
	return ""
}

PortEntry :: struct {
	mp_type: u8,
	pos:     Vec3,
	modes:   u32,
}

pair_teleports :: proc(ports: map[u8][dynamic]PortEntry, out: ^[dynamic]TeleportPair) {
	for _, entries in ports {
		for s, i in entries {
			if s.mp_type == 11 do continue
			for d, j in entries {
				if i != j && d.mp_type != 10 && (s.modes & d.modes) != 0 {
					append(out, TeleportPair{s.pos, d.pos})
				}
			}
		}
	}
}

Plane :: struct {
	n: Vec3,
	d: f64,
}

Capsule :: struct {
	a:         Vec3,
	ab:        Vec3,
	length_sq: f64,
	r:         f64,
}

ForceVolume :: struct {
	marker:      Frame,
	planes:      [dynamic]Plane,
	has_capsule: bool,
	capsule:     Capsule,
	flags:       u32,
	axial:       [2]f64,
	center:      [2]f64,
	radial:      [2]f64,
}

volume_contains :: proc(v: ForceVolume, pt: Vec3, radius: f64) -> bool {
	if v.has_capsule {
		t := clamp(vdot(vsub(pt, v.capsule.a), v.capsule.ab) / max(v.capsule.length_sq, 1e-12), 0.0, 1.0)
		d := vsub(vsub(pt, v.capsule.a), vscale(v.capsule.ab, t))
		r := v.capsule.r + radius
		return vdot(d, d) <= r * r
	}
	for pl in v.planes {
		if vdot(pl.n, pt) + pl.d > radius do return false
	}
	return true
}

force_volumes :: proc(c: ^Cache, model, ph: int, allocator := context.temp_allocator) -> [dynamic]ForceVolume {
	res := make([dynamic]ForceVolume, 0, 8, allocator)
	render, ok_r := cache_ref(c, model)
	if !ok_r do return res
	markers, nodes := marker_frames(c, render.offset, context.temp_allocator)
	bodies, _ := cache_block(c, ph + 0x58, 0xB0, context.temp_allocator)
	body_node := int(cache_i16(c, bodies[0])) if len(bodies) > 0 else -1
	fr := nodes[body_node] if (body_node >= 0 && body_node < len(nodes)) else identity_frame()
	mats, _ := cache_block(c, ph + 0x64, 12, context.temp_allocator)
	types, _ := cache_block(c, ph + 0x34, 104, context.temp_allocator)
	plane_recs, _ := cache_block(c, ph + 0xC4, 16, context.temp_allocator)

	ShapeKind :: struct { kind, field, stride: int }
	for sk in ([3]ShapeKind{{4, 0xAC, 0x80}, {2, 0x94, 0xB0}, {1, 0x88, 0x60}}) {
		cursor := 0
		shapes, _ := cache_block(c, ph + sk.field, sk.stride, context.temp_allocator)
		for s in shapes {
			count := int(cache_i32(c, s + 0x74)) if sk.kind == 4 else 0
			pstart := cursor
			cursor += count
			mat := int(cache_i16(c, s + 4))
			if mat < 0 || c.data[s + 0x1E] == 255 do continue
			idx := int(cache_i16(c, mats[mat] + 8))
			if idx < 0 do continue
			t := types[idx]
			flags := cache_u32(c, t)
			if (flags & ((1 << 3) | (1 << 5) | (1 << 29))) != 0 do continue
			mk, ok_mk := markers[cache_u32(c, t + 8)]
			if !ok_mk do mk = identity_frame()
			axial := [2]f64{f64(cache_f32(c, t + 48)), f64(cache_f32(c, t + 52))}
			radial := [2]f64{f64(cache_f32(c, t + 32)), f64(cache_f32(c, t + 36))}
			center := [2]f64{f64(cache_f32(c, t + 40)), f64(cache_f32(c, t + 44))}
			if axial[0] == 0 && radial[0] == 0 && center[0] == 0 do continue

			fv := ForceVolume{marker = mk, flags = flags, axial = axial, center = center, radial = radial}
			fv.planes = make([dynamic]Plane, 0, 8, allocator)
			if sk.kind == 4 {
				for p in plane_recs[pstart:cursor] {
					n := frame_vector(fr, cache_xyz(c, p))
					append(&fv.planes, Plane{n, f64(cache_f32(c, p + 12)) - vdot(n, fr.origin)})
				}
			} else if sk.kind == 2 {
				box := frame_compose(fr, Frame{
					axes = {cache_xyz(c, s + 0x70), cache_xyz(c, s + 0x80), cache_xyz(c, s + 0x90)},
					origin = cache_xyz(c, s + 0xA0),
				})
				ext := cache_xyz(c, s + 0x40)
				for ai in 0 ..< 3 {
					for sign in ([2]f64{-1, 1}) {
						n := vscale(box.axes[ai], sign)
						append(&fv.planes, Plane{n, -vdot(n, box.origin) - ext[ai]})
					}
				}
			} else {
				a := frame_point(fr, cache_xyz(c, s + 0x40))
				b := frame_point(fr, cache_xyz(c, s + 0x50))
				ab := vsub(b, a)
				fv.has_capsule = true
				fv.capsule = Capsule{a, ab, vdot(ab, ab), f64(cache_f32(c, s + 0x30))}
			}
			append(&res, fv)
		}
	}
	return res
}

force_step :: proc(target: Vec3, acceleration, limit, dt: f64, velocity: Vec3) -> Vec3 {
	if acceleration == 0 || limit == 0 || vdot(target, target) < 1e-12 do return {}
	step := math.abs(acceleration) * dt
	goal := math.copy_sign(limit, acceleration) - vdot(velocity, target)
	return vscale(target, min(step, max(-step, goal)))
}

simulate_force :: proc(volumes: []ForceVolume, initial, up: Vec3, profile: PhysicsProfile, scale: f64, allocator := context.temp_allocator) -> ([dynamic]Vec3, Vec3, bool) {
	radius := profile.radius / scale
	pos := initial
	vel := Vec3{}
	dt := 1.0 / 30.0
	trace := make([dynamic]Vec3, 0, 64, allocator)
	exited := false
	for _ in 0 ..< 240 {
		overlaps := make([dynamic]ForceVolume, 0, len(volumes), context.temp_allocator)
		has_zero_g := false
		for v in volumes {
			if volume_contains(v, pos, radius) {
				append(&overlaps, v)
				if (v.flags & 4) != 0 do has_zero_g = true
			}
		}
		if len(overlaps) == 0 { exited = true; break }
		delta := Vec3{} if has_zero_g else vscale(up, -profile.gravity * dt / scale)
		for v in overlaps {
			axis := v.marker.axes[0]
			diff := vsub(v.marker.origin, pos)
			rad := vsub(diff, vscale(axis, vdot(axis, diff)))
			delta = vadd(delta, force_step(axis, v.axial[0] / scale, v.axial[1] / scale, dt, vel))
			delta = vadd(delta, force_step(vunit(rad), v.center[0] / scale, v.center[1] / scale, dt, vel))
			delta = vadd(delta, force_step(vunit(diff), v.radial[0] / scale, v.radial[1] / scale, dt, vel))
		}
		vel = vadd(vel, delta)
		pos = vadd(pos, vscale(vel, dt))
		append(&trace, pos)
	}
	if !exited do return nil, {}, false
	travel := vsub(pos, initial)
	vert := vdot(travel, up)
	lat := math.sqrt(max(0.0, vdot(travel, travel) - vert * vert))
	if len(trace) < 2 || (vert < radius && lat < radius) do return nil, {}, false
	return trace, vel, true
}

world_trajectory :: proc(world: Frame, initial: Vec3, trace: []Vec3, vel: Vec3, height: f64, allocator := context.allocator) -> LaunchSeg {
	feet := Vec3{0, 0, -height * 0.5}
	pts := make([dynamic]Vec3, len(trace), allocator)
	for p, i in trace do pts[i] = vadd(frame_point(world, p), feet)
	return LaunchSeg{
		start = vadd(frame_point(world, initial), feet),
		exit_point = pts[len(pts) - 1],
		velocity = frame_vector(world, vel),
		trace = pts,
	}
}

extract_launch :: proc(c: ^Cache, obj: PlacedObj, profile: PhysicsProfile, allocator := context.allocator) -> (LaunchEntry, bool) {
	model, ok_m := cache_ref(c, obj.tag.offset + 0x34)
	if !ok_m do return {}, false
	ph, ok_p := cache_ref(c, model.offset + 0x30)
	if !ok_p || cache_i32(c, ph.offset + 0x34) == 0 do return {}, false
	vols := force_volumes(c, model.offset, ph.offset, context.temp_allocator)
	world := world_frame(c, obj.placement)
	scale := math.sqrt(vdot(world.axes[0], world.axes[0]))
	up := Vec3{world.axes[0][2] / scale, world.axes[1][2] / scale, world.axes[2][2] / scale}

	has_base := false
	base := Vec3{}
	base_z: f64 = 1e30
	for v in vols {
		if v.axial[0] > 0 && v.axial[1] > 0 && vdot(v.marker.axes[0], up) > 0.05 {
			z := vdot(v.marker.origin, up)
			if !has_base || z < base_z {
				has_base = true
				base_z = z
				base = v.marker.origin
			}
		}
	}
	if !has_base do return {}, false
	pts, vel, ok_sim := simulate_force(vols[:], base, up, profile, scale, context.temp_allocator)
	if !ok_sim do return {}, false

	entry := LaunchEntry{
		primary = world_trajectory(world, base, pts[:], vel, profile.height, allocator),
		alternates = make([dynamic]LaunchSeg, 0, 16, allocator),
	}
	prev := base
	for samp in pts {
		if vdist(samp, base) * scale > 3.0 do break
		if vdist(samp, prev) * scale < 0.20 do continue
		prev = samp
		if apts, avel, ok_a := simulate_force(vols[:], samp, up, profile, scale, context.temp_allocator); ok_a {
			append(&entry.alternates, world_trajectory(world, samp, apts[:], avel, profile.height, allocator))
		}
		if len(entry.alternates) == 16 do break
	}
	return entry, true
}

scenario_extract :: proc(c: ^Cache, allocator := context.allocator) -> (SceneData, string) {
	scnrs := cache_group(c, "scnr", context.temp_allocator)
	if len(scnrs) == 0 do return {}, "missing scnr tag"
	scenario := scnrs[0].offset
	prof, perr := scenario_physics(c)
	if perr != "" do return {}, perr

	sd := SceneData{
		physics = prof,
		markers = make([dynamic]Marker, 0, 128, allocator),
		teleports = make([dynamic]TeleportPair, 0, 16, allocator),
		launches = make([dynamic]LaunchEntry, 0, 16, allocator),
		kill_boxes = make([dynamic]TriggerBox, 0, 16, allocator),
		safe_boxes = make([dynamic]TriggerBox, 0, 16, allocator),
		hazard_boxes = make([dynamic]TurretHazard, 0, 8, allocator),
	}

	objs, oerr := scenario_objects(c, context.temp_allocator)
	if oerr != "" do return sd, oerr

	has_mp_spawns := false
	for o in objs {
		if o.mp_type == 12 && !strings.contains(o.tag.name, "respawn_point_invisible") {
			has_mp_spawns = true; break
		}
	}
	if !has_mp_spawns {
		starts, _ := cache_block(c, scenario + 0x254, 24, context.temp_allocator)
		for p, i in starts {
			append(&sd.markers, Marker{"spawn", cache_xyz(c, p), fmt.aprintf("player_starting_locations[%d]", i, allocator = allocator)})
		}
	}

	mobile_parents := mobile_platform_parent_names(c, context.temp_allocator)
	ports := make(map[u8][dynamic]PortEntry, 16, context.temp_allocator)

	for o in objs {
		if o.has_mp && mobile_parents[int(cache_i16(c, o.mp + 0x16))] do continue
		p := cache_xyz(c, o.placement + 8)
		name := fmt.aprintf("%s[%d] %s", o.kind, o.index, o.tag.name, allocator = allocator)
		if o.kind == "equipment" || o.kind == "weapon" {
			if !strings.contains(o.tag.name, "forge_ball") {
				append(&sd.markers, Marker{o.kind, p, name})
			}
		} else if o.mp_type == 12 {
			if !has_mp_spawns || !strings.contains(o.tag.name, "respawn_point_invisible") {
				append(&sd.markers, Marker{"spawn", p, name})
			}
		} else if o.mp_type >= 14 && o.mp_type <= 23 {
			append(&sd.markers, Marker{"objective", p, name})
		} else if o.mp_type >= 9 && o.mp_type <= 11 {
			defs, _ := cache_block(c, o.tag.offset + 0xEC, 0xC4, context.temp_allocator)
			def := defs[0]
			m1 := u32(cache_u16(c, o.mp + 4)); if m1 == 0 do m1 = 0x3FF
			m2 := u32(cache_u16(c, def)); if m2 == 0 do m2 = 0x3FF
			modes := m1 & m2
			sym := cache_u32(c, o.mp)
			modes = (modes if sym != 2 else 0) | ((modes << 10) if sym != 1 else 0)
			if (c.data[def + 3] & 1) == 0 {
				ch := c.data[o.mp + 0x12]
				arr := ports[ch]
				append(&arr, PortEntry{o.mp_type, p, modes})
				ports[ch] = arr
			}
		}

		if (o.kind == "crate" || o.kind == "scenery" || o.kind == "machine") && o.mp_type < 9 {
			if le, ok_l := extract_launch(c, o, prof, allocator); ok_l {
				le.name = name
				append(&sd.launches, le)
			}
		}
	}

	pair_teleports(ports, &sd.teleports)
	if terr := turret_hazards(c, scenario, &sd.hazard_boxes); terr != "" do return sd, terr
	if kerr := trigger_boxes(c, scenario, 0x48C, &sd.kill_boxes); kerr != "" do return sd, kerr
	if serr := trigger_boxes(c, scenario, 0x498, &sd.safe_boxes); serr != "" do return sd, serr
	return sd, ""
}
