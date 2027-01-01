#+feature dynamic-literals
package navmesh

// Unified native Odin navmesh tool.
// Subcommands:
//   navmesh [generate] [--disc D] [--dlc D] [--output D] [--build D] [--bake-giants P] [--all-paths] [--jobs N] [--cell-size F] [--cell-height F] [maps...]
//   navmesh audit      [--output D] [--jobs N]
//   navmesh render     [--output D] [--jobs N]

import "core:encoding/endian"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

// ---- Geometry Binary Writer (TRI1) ----

write_tri1 :: proc(path: string, s1_a, s1_b, s2_a, s2_b: []Tri) -> bool {
	c1 := len(s1_a) + len(s1_b)
	c2 := len(s2_a) + len(s2_b)
	total_bytes := 4 + 4 + c1 * 36 + 4 + c2 * 36
	buf := make([]u8, total_bytes)
	defer delete(buf)

	copy(buf[0:4], "TRI1")
	pos := 4
	write_sec :: proc(buf: []u8, pos: ^int, a, b: []Tri) {
		endian.put_u32(buf[pos^ : pos^ + 4], .Little, u32(len(a) + len(b)))
		pos^ += 4
		for list in ([2][]Tri{a, b}) {
			for t in list {
				for v in t {
					endian.put_f32(buf[pos^ : pos^ + 4], .Little, f32(v[0])); pos^ += 4
					endian.put_f32(buf[pos^ : pos^ + 4], .Little, f32(v[1])); pos^ += 4
					endian.put_f32(buf[pos^ : pos^ + 4], .Little, f32(v[2])); pos^ += 4
				}
			}
		}
	}
	write_sec(buf, &pos, s1_a, s1_b)
	write_sec(buf, &pos, s2_a, s2_b)
	return os.write_entire_file(path, buf) == nil
}

read_tri1_first_section :: proc(path: string, allocator := context.allocator) -> ([]Tri, string) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil || len(data) < 8 do return nil, "bad triangle file"
	if string(data[:4]) != "TRI1" do return nil, "bad triangle file"
	count, _ := endian.get_u32(data[4:8], .Little)
	if len(data) < 8 + int(count) * 36 do return nil, "truncated TRI1"
	tris := make([]Tri, int(count), allocator)
	pos := 8
	for i in 0 ..< int(count) {
		for vi in 0 ..< 3 {
			x, _ := endian.get_f32(data[pos : pos + 4], .Little); pos += 4
			y, _ := endian.get_f32(data[pos : pos + 4], .Little); pos += 4
			z, _ := endian.get_f32(data[pos : pos + 4], .Little); pos += 4
			tris[i][vi] = {f64(x), f64(y), f64(z)}
		}
	}
	return tris, ""
}

read_raw_faces :: proc(path: string, allocator := context.allocator) -> ([]Tri, string) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil || len(data) % 36 != 0 do return nil, "bad faces file"
	count := len(data) / 36
	tris := make([]Tri, count, allocator)
	pos := 0
	for i in 0 ..< count {
		for vi in 0 ..< 3 {
			x, _ := endian.get_f32(data[pos : pos + 4], .Little); pos += 4
			y, _ := endian.get_f32(data[pos : pos + 4], .Little); pos += 4
			z, _ := endian.get_f32(data[pos : pos + 4], .Little); pos += 4
			tris[i][vi] = {f64(x), f64(y), f64(z)}
		}
	}
	return tris, ""
}

// ---- GENERATE ----

discover_mp_maps :: proc(roots: []string, allocator := context.allocator) -> (map[string]string, string) {
	paths := make(map[string]string, 32, allocator)
	walk_dir :: proc(dir: string, paths: ^map[string]string, allocator: type_of(context.allocator)) -> string {
		entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
		if err != nil do return ""
		names := make([dynamic]string, 0, len(entries), context.temp_allocator)
		for e in entries do append(&names, e.name)
		slice.sort(names[:])
		for nm in names {
			full := pjoin({dir, nm}, context.temp_allocator)
			fi, serr := os.stat(full, context.temp_allocator)
			if serr != nil do continue
			if fi.type == .Directory {
				if werr := walk_dir(full, paths, allocator); werr != "" do return werr
				continue
			}
			if !strings.has_suffix(nm, ".map") do continue
			f, ferr := os.open(full, {.Read})
			if ferr != nil do continue
			hdr: [0x140]u8
			n, _ := os.read(f, hdr[:])
			os.close(f)
			if n < 0x13E || string(hdr[:8]) != "head\x00\x00\x00\x0b" || hdr[0x13C] != 0 || hdr[0x13D] != 1 {
				continue
			}
			stem := nm[:len(nm) - 4]
			if existing, dup := paths^[stem]; dup && existing != full {
				return fmt.tprintf("duplicate map basename: %s and %s", full, existing)
			}
			paths^[strings.clone(stem, allocator)] = strings.clone(full, allocator)
		}
		return ""
	}
	for r in roots {
		if os.exists(r) {
			if err := walk_dir(r, &paths, allocator); err != "" do return paths, err
		}
	}
	return paths, ""
}

format_scenario_records :: proc(sd: ^SceneData, cell, height: f64, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(allocator)
	p := sd.physics
	fmt.sbprintfln(&sb, "agent %v %v %v %v %v %v %v %v", p.radius, p.height, p.step, p.slope, p.jump_velocity, p.speed, p.gravity, p.air_acceleration)
	fmt.sbprintfln(&sb, "grid %v %v 128", cell, height)
	for m in sd.markers {
		fmt.sbprintfln(&sb, "marker %s %v %v %v %s", m.kind, m.pos[0], m.pos[1], m.pos[2], m.name)
	}
	for tp in sd.teleports {
		fmt.sbprintfln(&sb, "teleport %v %v %v %v %v %v", tp.src[0], tp.src[1], tp.src[2], tp.dst[0], tp.dst[1], tp.dst[2])
	}
	write_seg :: proc(sb: ^strings.Builder, label: string, seg: LaunchSeg) {
		fmt.sbprintfln(sb, "%s %v %v %v %v %v %v %v %v %v", label,
			seg.start[0], seg.start[1], seg.start[2],
			seg.exit_point[0], seg.exit_point[1], seg.exit_point[2],
			seg.velocity[0], seg.velocity[1], seg.velocity[2])
		fmt.sbprintf(sb, "trace %d", len(seg.trace))
		for pt in seg.trace {
			fmt.sbprintf(sb, " %v %v %v", pt[0], pt[1], pt[2])
		}
		strings.write_byte(sb, '\n')
	}
	for le in sd.launches {
		write_seg(&sb, "launch", le.primary)
		for alt in le.alternates do write_seg(&sb, "launch_alt", alt)
	}
	for b in sd.kill_boxes {
		fmt.sbprintfln(&sb, "exclude %v %v %v %v %v %v %v %v %v %v %v %v",
			b[0][0], b[0][1], b[0][2], b[1][0], b[1][1], b[1][2], b[2][0], b[2][1], b[2][2], b[3][0], b[3][1], b[3][2])
	}
	for b in sd.safe_boxes {
		fmt.sbprintfln(&sb, "safe %v %v %v %v %v %v %v %v %v %v %v %v",
			b[0][0], b[0][1], b[0][2], b[1][0], b[1][1], b[1][2], b[2][0], b[2][1], b[2][2], b[3][0], b[3][1], b[3][2])
	}
	for h in sd.hazard_boxes {
		b := h.box
		fmt.sbprintfln(&sb, "turret %v %v %v %v %v %v %v %v %v %v %v %v %v %v %v %v",
			b[0][0], b[0][1], b[0][2], b[1][0], b[1][1], b[1][2], b[2][0], b[2][1], b[2][2], b[3][0], b[3][1], b[3][2],
			h.origin[0], h.origin[1], h.origin[2], h.minimum)
	}
	return strings.to_string(sb)
}

generate_mobile_platforms :: proc(c: ^Cache, map_name: string, prof: PhysicsProfile, dest, build: string) -> string {
	plats, err := mobile_platforms(c, context.temp_allocator)
	if err != "" do return err
	apron := 2.2
	for plat in plats {
		min_x, max_x: f64 = 1e30, -1e30
		min_y, max_y: f64 = 1e30, -1e30
		min_z, max_z: f64 = 1e30, -1e30
		for t in plat.tris {
			for v in t {
				min_x = min(min_x, v[0]); max_x = max(max_x, v[0])
				min_y = min(min_y, v[1]); max_y = max(max_y, v[1])
				min_z = min(min_z, v[2]); max_z = max(max_z, v[2])
			}
		}
		gz := min_z + 0.02
		ax0, ax1 := min_x - apron, max_x + apron
		ay0, ay1 := min_y - apron, max_y + apron
		apron_tris := [2]Tri{
			{{ax0, ay0, gz}, {ax1, ay0, gz}, {ax1, ay1, gz}},
			{{ax0, ay0, gz}, {ax1, ay1, gz}, {ax0, ay1, gz}},
		}
		out_name := fmt.tprintf("%s.%s.obj.nav", map_name, plat.basename)
		tmp := pjoin({dest, "work", fmt.tprintf("obj-%s-%s-%d", map_name, plat.basename, time.now()._nsec % 100000)}, context.temp_allocator)
		_ = os.make_directory_all(tmp)
		defer _ = os.remove_all(tmp)

		geom := pjoin({tmp, "geometry"}, context.temp_allocator)
		tags := pjoin({tmp, "scenario"}, context.temp_allocator)
		nav := pjoin({tmp, out_name}, context.temp_allocator)
		if !write_tri1(geom, plat.tris[:], apron_tris[:], nil, nil) do return "failed writing obj TRI1"
		recs := fmt.tprintf(
			"agent %v %v %v %v %v %v %v %v\n"+
			"grid 0.06 0.02 128\n"+
			"marker objective %v %v %v bounds_min\n"+
			"marker objective %v %v %v bounds_max\n"+
			"marker spawn %v 0 %v apron_rear\n"+
			"marker spawn %v 0 %v apron_front\n"+
			"marker spawn 0 %v %v apron_right\n"+
			"marker spawn 0 %v %v apron_left\n",
			prof.radius, prof.height, prof.step, prof.slope, prof.jump_velocity, prof.speed, prof.gravity, prof.air_acceleration,
			min_x, min_y, min_z, max_x, max_y, max_z,
			min_x - 1.0, gz, max_x + 1.0, gz, min_y - 1.0, gz, max_y + 1.0, gz,
		)
		_ = os.write_entire_file(tags, transmute([]u8)recs)
		st, out, stderr, perr := os.process_exec({command = {pjoin({build, "navmesh_build"}, context.temp_allocator), geom, tags, nav}}, context.temp_allocator)
		_ = os.write_entire_file(pjoin({dest, "work", fmt.tprintf("obj-%s-%s.log", map_name, plat.basename)}, context.temp_allocator),
			transmute([]u8)fmt.tprintf("%s%s", string(out), string(stderr)))
		if perr != nil || st.exit_code != 0 do return fmt.tprintf("obj-%s-%s: navmesh_build exited %d", map_name, plat.basename, st.exit_code)
		_ = os.rename(nav, pjoin({dest, "out", out_name}, context.temp_allocator))
	}
	return ""
}

generate_mobile_giants :: proc(c: ^Cache, dest, build: string) -> string {
	plats, err := mobile_giant_platforms(c, context.temp_allocator)
	if err != "" do return err
	for plat in plats {
		min_x, max_x: f64 = 1e30, -1e30
		min_y, max_y: f64 = 1e30, -1e30
		min_z, max_z: f64 = 1e30, -1e30
		for t in plat.tris {
			for v in t {
				min_x = min(min_x, v[0]); max_x = max(max_x, v[0])
				min_y = min(min_y, v[1]); max_y = max(max_y, v[1])
				min_z = min(min_z, v[2]); max_z = max(max_z, v[2])
			}
		}
		out_name := fmt.tprintf("%s.obj.nav", plat.basename)
		tmp := pjoin({dest, "work", fmt.tprintf("obj-giant-%s-%d", plat.basename, time.now()._nsec % 100000)}, context.temp_allocator)
		_ = os.make_directory_all(tmp)
		defer _ = os.remove_all(tmp)
		geom := pjoin({tmp, "geometry"}, context.temp_allocator)
		tags := pjoin({tmp, "scenario"}, context.temp_allocator)
		nav := pjoin({tmp, out_name}, context.temp_allocator)
		if !write_tri1(geom, plat.tris[:], nil, nil, nil) do return "failed writing giant TRI1"
		recs := fmt.tprintf(
			"agent 0.28 0.72 0.35 45.0 2.55 2.25 4.1712594 0.5\n"+
			"grid 0.08 0.025 128\n"+
			"marker objective %v %v %v bounds_min\n"+
			"marker objective %v %v %v bounds_max\n"+
			"marker spawn -5.2 0.0 0.0 scarab_rear_lower\n"+
			"marker spawn -2.5 0.0 0.0 scarab_core_bay\n"+
			"marker spawn -3.0 0.0 2.8 scarab_rear_upper\n"+
			"marker spawn 1.5 0.0 2.8 scarab_front_upper\n"+
			"marker spawn 0.0 2.0 0.5 scarab_side_left\n"+
			"marker spawn 0.0 -2.0 0.5 scarab_side_right\n",
			min_x, min_y, min_z, max_x, max_y, max_z,
		)
		_ = os.write_entire_file(tags, transmute([]u8)recs)
		st, out, stderr, perr := os.process_exec({command = {pjoin({build, "navmesh_build"}, context.temp_allocator), geom, tags, nav}}, context.temp_allocator)
		_ = os.write_entire_file(pjoin({dest, "work", fmt.tprintf("obj-giant-%s.log", plat.basename)}, context.temp_allocator),
			transmute([]u8)fmt.tprintf("%s%s", string(out), string(stderr)))
		if perr != nil || st.exit_code != 0 do return fmt.tprintf("obj-giant-%s: navmesh_build exited %d", plat.basename, st.exit_code)
		_ = os.rename(nav, pjoin({dest, "out", out_name}, context.temp_allocator))
		fmt.printfln("%s: baked (%d hull tris, z=[%.2f,%.2f])", out_name, len(plat.tris), min_z, max_z)
	}
	return ""
}

generate_one_map :: proc(path, name, dest, build: string, cell_ov, height_ov: f64, all_paths: bool) -> (string, string) {
	cell, height := 0.07, 0.025
	switch name {
	case "spacecamp", "shrine": cell, height = 0.06, 0.02
	case "fortress":            cell, height = 0.055, 0.025
	}
	if cell_ov > 0 do cell = cell_ov
	if height_ov > 0 do height = height_ov

	t0 := time.tick_now()
	tmp := pjoin({dest, "work", fmt.tprintf("%s-%d", name, time.now()._nsec % 100000)}, context.temp_allocator)
	_ = os.make_directory_all(tmp)
	defer _ = os.remove_all(tmp)

	geom := pjoin({tmp, "geometry"}, context.temp_allocator)
	tags := pjoin({tmp, "scenario"}, context.temp_allocator)
	nav := pjoin({tmp, fmt.tprintf("%s.nav", name)}, context.temp_allocator)

	c, cerr := cache_open(path)
	if cerr != "" do return "", cerr
	defer cache_close(&c)

	sd, serr := scenario_extract(&c, context.temp_allocator)
	if serr != "" do return "", serr

	bsp_tris := make([dynamic]Tri, 0, 16384, context.temp_allocator)
	obj_tris := make([dynamic]Tri, 0, 8192, context.temp_allocator)
	soft_tris := make([dynamic]Tri, 0, 1024, context.temp_allocator)
	blk_tris := make([dynamic]Tri, 0, 1024, context.temp_allocator)
	if e := collision_extract(&c, &bsp_tris); e != "" do return "", e
	if e := placed_geometry(&c, false, &obj_tris); e != "" do return "", e
	if e := collision_barriers(&c, &soft_tris); e != "" do return "", e
	if e := placed_geometry(&c, true, &blk_tris); e != "" do return "", e
	if !write_tri1(geom, bsp_tris[:], obj_tris[:], soft_tris[:], blk_tris[:]) do return "", "failed writing TRI1"

	rec_str := format_scenario_records(&sd, cell, height, context.temp_allocator)
	_ = os.write_entire_file(tags, transmute([]u8)rec_str)

	st, out, stderr, perr := os.process_exec({command = {pjoin({build, "navmesh_build"}, context.temp_allocator), geom, tags, nav}}, context.temp_allocator)
	_ = os.write_entire_file(pjoin({dest, "work", fmt.tprintf("%s.log", name)}, context.temp_allocator),
		transmute([]u8)fmt.tprintf("%s%s", string(out), string(stderr)))
	if perr != nil || st.exit_code != 0 do return "", fmt.tprintf("%s: navmesh_build exited %d: %s", name, st.exit_code, string(stderr))

	elapsed := time.duration_seconds(time.tick_since(t0))

	vcmd := make([dynamic]string, 0, 6, context.temp_allocator)
	append(&vcmd, pjoin({build, "navmesh_validate"}, context.temp_allocator))
	if all_paths do append(&vcmd, "--all-paths")
	append(&vcmd, "--dump", tmp, nav)
	vst, vout, verr, vperr := os.process_exec({command = vcmd[:]}, context.temp_allocator)
	if vperr != nil || vst.exit_code != 0 do return "", fmt.tprintf("%s: %s", name, string(verr))

	qa_val, jerr := json.parse(vout, .JSON, parse_integers = true, allocator = context.temp_allocator)
	if jerr != .None do return "", fmt.tprintf("%s: invalid validate JSON", name)
	qa_obj, _ := j_obj(qa_val)
	fi, _ := os.stat(nav, context.temp_allocator)
	qa_obj["source"] = path
	qa_obj["seconds"] = elapsed
	qa_obj["bytes"] = i64(fi.size)
	qa_obj["bsp_triangles"] = i64(len(bsp_tris))
	qa_obj["placed_triangles"] = i64(len(obj_tris))
	qa_obj["design_triangles"] = i64(len(soft_tris))
	qa_obj["blocker_triangles"] = i64(len(blk_tris))
	qa_obj["launch_inputs"] = i64(len(sd.launches))
	qa_obj["teleport_inputs"] = i64(len(sd.teleports))
	qa_obj["kill_volumes"] = i64(len(sd.kill_boxes))
	qa_obj["safe_volumes"] = i64(len(sd.safe_boxes))
	qa_obj["hazards"] = i64(len(sd.hazard_boxes))
	qa_obj["cell_size"] = cell
	qa_obj["cell_height"] = height

	_ = os.rename(geom, pjoin({dest, "work", fmt.tprintf("%s.geometry", name)}, context.temp_allocator))
	_ = os.rename(tags, pjoin({dest, "work", fmt.tprintf("%s.scenario", name)}, context.temp_allocator))
	for suf in ([2]string{".faces", ".points"}) {
		_ = os.rename(pjoin({tmp, fmt.tprintf("%s%s", name, suf)}, context.temp_allocator),
			pjoin({dest, "work", fmt.tprintf("%s%s", name, suf)}, context.temp_allocator))
	}
	_ = os.rename(nav, pjoin({dest, "out", fmt.tprintf("%s.nav", name)}, context.temp_allocator))
	qa_bytes, _ := json.marshal(qa_obj, {pretty = true, use_spaces = true, spaces = 2}, context.temp_allocator)
	_ = os.write_entire_file(pjoin({dest, "work", fmt.tprintf("%s.json", name)}, context.temp_allocator), qa_bytes)

	if merr := generate_mobile_platforms(&c, name, sd.physics, dest, build); merr != "" do return "", merr

	pv, _ := j_get(qa_val, "polygons")
	spv, _ := j_get(qa_val, "spawn_pairs")
	spb, _ := json.marshal(spv, allocator = context.temp_allocator)
	return fmt.tprintf("%s: %d polygons, %.2fs, spawn pairs %s", name, j_int(pv), elapsed, string(spb)), ""
}

// ---- FLOOR AUDIT ----

point_to_seg_dist :: proc(p, a, b: Vec3) -> f64 {
	e := vsub(b, a)
	d2 := vdot(e, e)
	u := clamp(vdot(vsub(p, a), e) / max(d2, 1e-12), 0.0, 1.0)
	return vdist(p, vadd(a, vscale(e, u)))
}

audit_one_map :: proc(work, name: string) -> (json.Value, string) {
	all_faces, err1 := read_tri1_first_section(pjoin({work, fmt.tprintf("%s.geometry", name)}, context.temp_allocator), context.temp_allocator)
	if err1 != "" do return nil, err1
	detail_tris, err2 := read_raw_faces(pjoin({work, fmt.tprintf("%s.faces", name)}, context.temp_allocator), context.temp_allocator)
	if err2 != "" do return nil, err2

	UpFace :: struct { t: Tri, min_x, min_y, max_x, max_y: f64, u, v: Vec3, det: f64 }
	faces := make([dynamic]UpFace, 0, len(all_faces) / 2, context.temp_allocator)
	for f in all_faces {
		u := vsub(f[1], f[0])
		v := vsub(f[2], f[0])
		n := vcross(u, v)
		if n[2] <= 1e-8 do continue
		append(&faces, UpFace{
			t = f,
			min_x = min(f[0][0], min(f[1][0], f[2][0])),
			min_y = min(f[0][1], min(f[1][1], f[2][1])),
			max_x = max(f[0][0], max(f[1][0], f[2][0])),
			max_y = max(f[0][1], max(f[1][1], f[2][1])),
			u = u, v = v, det = u[0]*v[1] - v[0]*u[1],
		})
	}

	samples := make([]Vec3, len(detail_tris), context.temp_allocator)
	for dt, i in detail_tris {
		samples[i] = {(dt[0][0]+dt[1][0]+dt[2][0])/3.0, (dt[0][1]+dt[1][1]+dt[2][1])/3.0, (dt[0][2]+dt[1][2]+dt[2][2])/3.0}
	}

	CellKey :: [2]int
	bins := make(map[CellKey][dynamic]int, 512, context.temp_allocator)
	for s, i in samples {
		ck := CellKey{int(math.floor(s[0] / 4.0)), int(math.floor(s[1] / 4.0))}
		arr := bins[ck]
		append(&arr, i)
		bins[ck] = arr
	}

	INF :: f64(1e30)
	errors := make([]f64, len(samples), context.temp_allocator)
	for i in 0 ..< len(errors) do errors[i] = INF

	for ck, idxs in bins {
		cx, cy := f64(ck[0]) * 4.0, f64(ck[1]) * 4.0
		nearby := make([dynamic]int, 0, 64, context.temp_allocator)
		for f, fi in faces {
			if f.max_x >= cx && f.min_x <= cx + 4.0 && f.max_y >= cy && f.min_y <= cy + 4.0 {
				append(&nearby, fi)
			}
		}
		if len(nearby) == 0 do continue
		for si in idxs {
			p := samples[si]
			best := INF
			for fi in nearby {
				f := faces[fi]
				x := p[0] - f.t[0][0]
				y := p[1] - f.t[0][1]
				s := (x * f.v[1] - y * f.v[0]) / f.det
				t := (f.u[0] * y - f.u[1] * x) / f.det
				if s >= -1e-6 && t >= -1e-6 && s + t <= 1.000001 {
					dz := math.abs(p[2] - (f.t[0][2] + s * f.u[2] + t * f.v[2]))
					if dz < best do best = dz
				}
			}
			errors[si] = best
		}
	}

	within := 0
	no_hit := 0
	finite := make([dynamic]f64, 0, len(samples), context.temp_allocator)
	outliers := make(json.Array, 0, 16)
	unsupported := make(json.Array, 0, 16)

	for err_v, si in errors {
		if err_v >= INF * 0.5 do no_hit += 1
		else do append(&finite, err_v)
		if err_v <= 0.20 { within += 1; continue }

		pt := samples[si]
		out_row := json.Array{pt[0], pt[1], pt[2], nil if err_v >= INF * 0.5 else err_v}
		append(&outliers, out_row)

		best3d := INF
		for f in faces {
			if f.max_x < pt[0] - 0.21 || f.min_x > pt[0] + 0.21 || f.max_y < pt[1] - 0.21 || f.min_y > pt[1] + 0.21 do continue
			n := vunit(vcross(f.u, f.v))
			pl := vdot(vsub(pt, f.t[0]), n)
			proj := vsub(pt, vscale(n, pl))
			d := min(point_to_seg_dist(pt, f.t[0], f.t[1]), min(point_to_seg_dist(pt, f.t[1], f.t[2]), point_to_seg_dist(pt, f.t[2], f.t[0])))
			e0 := vsub(f.t[1], f.t[0]); e1 := vsub(f.t[2], f.t[1]); e2 := vsub(f.t[0], f.t[2])
			in0 := vdot(vcross(e0, vsub(proj, f.t[0])), n) >= -1e-9
			in1 := vdot(vcross(e1, vsub(proj, f.t[1])), n) >= -1e-9
			in2 := vdot(vcross(e2, vsub(proj, f.t[2])), n) >= -1e-9
			if in0 && in1 && in2 do d = min(d, math.abs(pl))
			if d < best3d do best3d = d
		}
		if best3d > 0.20 {
			append(&unsupported, json.Array{pt[0], pt[1], pt[2], nil if best3d >= INF * 0.5 else best3d})
		}
	}

	p95: json.Value = nil
	if len(finite) > 0 {
		slice.sort(finite[:])
		idx := min(len(finite) - 1, int(f64(len(finite) - 1) * 0.95))
		p95 = finite[idx]
	}
	return json.Object{
		"map"         = strings.clone(name),
		"samples"     = i64(len(errors)),
		"within_020"  = i64(within),
		"no_hit"      = i64(no_hit),
		"p95"         = p95,
		"unsupported" = unsupported,
		"outliers"    = outliers,
	}, ""
}

// ---- RENDER (Pure-Odin Software Triangle/Line Rasterizer -> PNG) ----

render_tri_fill :: proc(img: []u8, w, h: int, pts: [3][2]f64, fill: [3]u8) {
	min_x := max(0, int(math.floor(min(pts[0][0], min(pts[1][0], pts[2][0])))))
	max_x := min(w - 1, int(math.ceil(max(pts[0][0], max(pts[1][0], pts[2][0])))))
	min_y := max(0, int(math.floor(min(pts[0][1], min(pts[1][1], pts[2][1])))))
	max_y := min(h - 1, int(math.ceil(max(pts[0][1], max(pts[1][1], pts[2][1])))))
	area := (pts[1][0] - pts[0][0])*(pts[2][1] - pts[0][1]) - (pts[2][0] - pts[0][0])*(pts[1][1] - pts[0][1])
	if math.abs(area) < 1e-6 do return
	inv := 1.0 / area
	for y := min_y; y <= max_y; y += 1 {
		py := f64(y) + 0.5
		for x := min_x; x <= max_x; x += 1 {
			px := f64(x) + 0.5
			w0 := ((pts[1][0] - px)*(pts[2][1] - py) - (pts[2][0] - px)*(pts[1][1] - py)) * inv
			w1 := ((pts[2][0] - px)*(pts[0][1] - py) - (pts[0][0] - px)*(pts[2][1] - py)) * inv
			w2 := 1.0 - w0 - w1
			if w0 >= 0 && w1 >= 0 && w2 >= 0 {
				off := (y * w + x) * 3
				img[off] = fill[0]; img[off + 1] = fill[1]; img[off + 2] = fill[2]
			}
		}
	}
}

render_one_map :: proc(base, name: string) -> string {
	work := pjoin({base, "work"}, context.temp_allocator)
	coll, e1 := read_tri1_first_section(pjoin({work, fmt.tprintf("%s.geometry", name)}, context.temp_allocator), context.temp_allocator)
	if e1 != "" do return e1
	mesh, e2 := read_raw_faces(pjoin({work, fmt.tprintf("%s.faces", name)}, context.temp_allocator), context.temp_allocator)
	if e2 != "" do return e2
	if len(mesh) == 0 do return "empty mesh"

	min_z, max_z: f64 = 1e30, -1e30
	for t in mesh { for v in t { min_z = min(min_z, v[2]); max_z = max(max_z, v[2]) } }

	proj :: proc(v: Vec3, iso: bool) -> ([2]f64, f64) {
		if iso {
			return {(v[0] - v[1]) * 0.707107, -(v[0] + v[1]) * 0.408248 - v[2] * 0.816497}, (v[0] + v[1]) * -0.57735 + v[2] * 0.57735
		}
		return {v[0], -v[1]}, v[2]
	}

	HEIGHT_PAL := [4][3]f64{{33, 99, 113}, {47, 153, 151}, {110, 193, 153}, {205, 210, 143}}

	for iso in ([2]bool{false, true}) {
		W :: 1600; H :: 1040
		img := make([]u8, W * H * 3, context.temp_allocator)
		for i := 0; i < W * H; i += 1 { img[i*3] = 16; img[i*3+1] = 23; img[i*3+2] = 29 }

		lo_x, lo_y, hi_x, hi_y: f64 = 1e30, 1e30, -1e30, -1e30
		for t in mesh {
			for v in t {
				p, _ := proj(v, iso)
				lo_x = min(lo_x, p[0]); hi_x = max(hi_x, p[0])
				lo_y = min(lo_y, p[1]); hi_y = max(hi_y, p[1])
			}
		}
		scale := min(f64(W - 120) / max(hi_x - lo_x, 1.0), f64(H - 196) / max(hi_y - lo_y, 1.0))
		sx := f64(W) * 0.5 - (lo_x + hi_x) * 0.5 * scale
		sy := f64(H) * 0.5 - (lo_y + hi_y) * 0.5 * scale + 20.0

		SortedTri :: struct { pts: [3][2]f64, depth: f64, col: [3]u8 }
		draw_layer :: proc(img: []u8, tris: []Tri, iso: bool, scale, sx, sy, min_z, max_z: f64, nav: bool, pal: [4][3]f64) {
			list := make([dynamic]SortedTri, 0, len(tris), context.temp_allocator)
			vdir := Vec3{-0.57735, -0.57735, 0.57735} if iso else Vec3{0, 0, 1}
			for t in tris {
				if !nav {
					tz_min := min(t[0][2], min(t[1][2], t[2][2]))
					tz_max := max(t[0][2], max(t[1][2], t[2][2]))
					if tz_min > max_z + 2 || tz_max < min_z - 2 do continue
					n := vcross(vsub(t[1], t[0]), vsub(t[2], t[0]))
					if vdot(n, vdir) < -1e-7 do continue
				}
				pts: [3][2]f64
				dsum := 0.0
				for v, vi in t {
					p, d := proj(v, iso)
					pts[vi] = {p[0]*scale + sx, p[1]*scale + sy}
					dsum += d
				}
				col: [3]u8
				if nav {
					zm := (t[0][2] + t[1][2] + t[2][2]) / 3.0
					fr := clamp((zm - min_z) / max(0.01, max_z - min_z), 0.0, 1.0) * 3.0
					seg := min(int(fr), 2)
					t01 := fr - f64(seg)
					for c in 0 ..< 3 do col[c] = u8(clamp(pal[seg][c] + (pal[seg + 1][c] - pal[seg][c]) * t01, 0, 255))
				} else {
					n := vunit(vcross(vsub(t[1], t[0]), vsub(t[2], t[0])))
					lt := clamp(vdot(n, Vec3{-0.35, -0.25, 0.83}), -0.6, 1.0)
					col = {u8(clamp(47 + lt*20, 0, 255)), u8(clamp(57 + lt*20, 0, 255)), u8(clamp(66 + lt*20, 0, 255))}
				}
				append(&list, SortedTri{pts, dsum / 3.0, col})
			}
			slice.sort_by(list[:], proc(a, b: SortedTri) -> bool { return a.depth < b.depth })
			for st in list do render_tri_fill(img, W, H, st.pts, st.col)
		}

		draw_layer(img, coll, iso, scale, sx, sy, min_z, max_z, false, HEIGHT_PAL)
		draw_layer(img, mesh, iso, scale, sx, sy, min_z, max_z, true, HEIGHT_PAL)
		out_path := pjoin({base, "renders", fmt.tprintf("%s%s.png", name, "_iso" if iso else "_top")}, context.temp_allocator)
		_ = write_png(out_path, W, H, 3, img)
	}
	return ""
}

// ---- CLI ----

main :: proc() {
	sub := "generate"
	arg_start := 1
	if len(os.args) >= 2 && (os.args[1] == "generate" || os.args[1] == "audit" || os.args[1] == "render") {
		sub = os.args[1]
		arg_start = 2
	}

	home := os.get_env("HOME", context.temp_allocator)
	root := pjoin({home, ".local", "share", "halo3"}, context.temp_allocator)
	disc := pjoin({root, "disc", "maps"}, context.temp_allocator)
	dlc := pjoin({root, "dlc"}, context.temp_allocator)
	output := "tmp/navmesh"
	build := "tmp/navmesh/build"
	bake_giants := ""
	all_paths := false
	jobs := 4
	cell_size := -1.0
	cell_height := -1.0
	maps := make([dynamic]string)

	for i := arg_start; i < len(os.args); i += 1 {
		a := os.args[i]
		if a == "-h" || a == "--help" {
			fmt.println("usage: navmesh [generate|audit|render] [--disc D] [--dlc D] [--output D] [--build D] [--bake-giants P] [--all-paths] [--jobs N] [--cell-size F] [--cell-height F] [maps...]")
			os.exit(0)
		}
		if a == "--all-paths" { all_paths = true; continue }
		if a == "--disc" && i + 1 < len(os.args) { i += 1; disc = os.args[i]; continue }
		if a == "--dlc" && i + 1 < len(os.args) { i += 1; dlc = os.args[i]; continue }
		if a == "--output" && i + 1 < len(os.args) { i += 1; output = os.args[i]; continue }
		if a == "--build" && i + 1 < len(os.args) { i += 1; build = os.args[i]; continue }
		if a == "--bake-giants" && i + 1 < len(os.args) { i += 1; bake_giants = os.args[i]; continue }
		if a == "--jobs" && i + 1 < len(os.args) { i += 1; jobs, _ = strconv.parse_int(os.args[i], 10); continue }
		if a == "--cell-size" && i + 1 < len(os.args) { i += 1; cell_size, _ = strconv.parse_f64(os.args[i]); continue }
		if a == "--cell-height" && i + 1 < len(os.args) { i += 1; cell_height, _ = strconv.parse_f64(os.args[i]); continue }
		append(&maps, a)
	}

	switch sub {
	case "audit":
		work := pjoin({output, "work"}, context.temp_allocator)
		out_dir := pjoin({output, "out"}, context.temp_allocator)
		entries, _ := os.read_all_directory_by_path(out_dir, context.temp_allocator)
		stems := make([dynamic]string, 0, len(entries), context.temp_allocator)
		for e in entries {
			if strings.has_suffix(e.name, ".nav") && !strings.has_suffix(e.name, ".obj.nav") {
				append(&stems, e.name[:len(e.name) - 4])
			}
		}
		slice.sort(stems[:])
		results := make(json.Array, 0, len(stems))
		for s in stems {
			v, err := audit_one_map(work, s)
			if err != "" { fmt.eprintfln("audit %s failed: %s", s, err); os.exit(1) }
			append(&results, v)
		}
		data, _ := json.marshal(results, {pretty = true, use_spaces = true, spaces = 2})
		_ = os.write_entire_file(pjoin({output, "floor_audit.json"}, context.temp_allocator), data)
		os.exit(0)

	case "render":
		_ = os.make_directory_all(pjoin({output, "renders"}, context.temp_allocator))
		flagships := [?]string{"riverworld", "guardian", "cyberdyne", "construct", "chill", "deadlock", "shrine", "zanzibar"}
		for name in flagships {
			if err := render_one_map(output, name); err != "" {
				fmt.eprintfln("render %s: %s", name, err)
			}
		}
		os.exit(0)

	case "generate":
		_ = os.make_directory_all(pjoin({output, "work"}, context.temp_allocator))
		_ = os.make_directory_all(pjoin({output, "out"}, context.temp_allocator))
		if bake_giants != "" {
			c, err := cache_open(bake_giants)
			if err != "" { fmt.eprintln(err); os.exit(1) }
			gerr := generate_mobile_giants(&c, output, build)
			cache_close(&c)
			if gerr != "" { fmt.eprintln(gerr); os.exit(1) }
			if len(maps) == 0 do os.exit(0)
		}
		paths, derr := discover_mp_maps({disc, dlc})
		if derr != "" { fmt.eprintln(derr); os.exit(1) }
		target_maps := make([dynamic]string)
		if len(maps) > 0 {
			for m in maps {
				if _, ok := paths[m]; !ok { fmt.eprintfln("no matching multiplayer cache for %s", m); os.exit(2) }
				append(&target_maps, m)
			}
		} else {
			for k in paths do append(&target_maps, k)
			slice.sort(target_maps[:])
		}
		if len(target_maps) == 0 { fmt.eprintln("no matching multiplayer caches"); os.exit(2) }

		GenQ :: struct {
			maps: []string, paths: map[string]string,
			dest, build: string, cell, height: f64, all_paths: bool,
			next: int, mu: sync.Mutex, failed: bool,
		}
		q := GenQ{maps = target_maps[:], paths = paths, dest = output, build = build, cell = cell_size, height = cell_height, all_paths = all_paths}
		nw := min(max(1, jobs), len(target_maps))
		ts := make([]^thread.Thread, nw)
		for i in 0 ..< nw {
			ts[i] = thread.create_and_start_with_poly_data(&q, proc(q: ^GenQ) {
				for {
					sync.mutex_lock(&q.mu)
					idx := q.next
					if idx >= len(q.maps) { sync.mutex_unlock(&q.mu); return }
					q.next += 1
					m := q.maps[idx]
					p := q.paths[m]
					sync.mutex_unlock(&q.mu)

					msg, err := generate_one_map(p, m, q.dest, q.build, q.cell, q.height, q.all_paths)
					sync.mutex_lock(&q.mu)
					if err != "" {
						fmt.eprintfln("FAIL %s: %s", m, err)
						q.failed = true
					} else {
						fmt.println(msg)
					}
					sync.mutex_unlock(&q.mu)
				}
			})
		}
		for t in ts { thread.join(t); thread.destroy(t) }
		os.exit(1 if q.failed else 0)
	}
}
