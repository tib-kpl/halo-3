#+feature dynamic-literals
package navmesh

// Unit tests for collision and scenario cache extraction.

import "core:encoding/endian"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

make_buffer :: proc(size := 0x1000) -> Cache {
	return Cache{
		base = 0x40000000,
		tag_file = 0,
		tag_size = u32(size),
		data = make([]u8, size),
		owns_data = true,
	}
}

buf_u16 :: proc(c: ^Cache, addr: int, v: u16) { endian.put_u16(c.data[addr:addr+2], .Big, v) }
buf_i16 :: proc(c: ^Cache, addr: int, v: i16) { endian.put_i16(c.data[addr:addr+2], .Big, v) }
buf_u32 :: proc(c: ^Cache, addr: int, v: u32) { endian.put_u32(c.data[addr:addr+4], .Big, v) }
buf_i32 :: proc(c: ^Cache, addr: int, v: i32) { endian.put_i32(c.data[addr:addr+4], .Big, v) }
buf_f32 :: proc(c: ^Cache, addr: int, v: f32) { endian.put_f32(c.data[addr:addr+4], .Big, v) }

buf_add_block :: proc(c: ^Cache, field, count, addr: int) {
	buf_u32(c, field, u32(count))
	buf_u32(c, field + 4, c.base + u32(addr))
	buf_u32(c, field + 8, 0)
}

make_quad_cache :: proc() -> (Cache, [4]Vec3) {
	c := make_buffer()
	buf_add_block(&c, 0x3C, 1, 0x100)
	buf_add_block(&c, 0x48, 4, 0x140)
	buf_add_block(&c, 0x54, 4, 0x180)
	buf_u16(&c, 0x100, 0); buf_u16(&c, 0x102, 0); buf_i16(&c, 0x104, 3); buf_i16(&c, 0x106, -1); buf_i16(&c, 0x108, -1)
	c.data[0x10A] = 0; c.data[0x10B] = 0
	edges := [4][6]u16{
		{0, 1, 1, 0xFFFF, 0, 0xFFFF},
		{2, 1, 0xFFFF, 2, 0xFFFF, 0},
		{2, 3, 3, 0xFFFF, 0, 0xFFFF},
		{3, 0, 0, 0xFFFF, 0, 0xFFFF},
	}
	pts := [4]Vec3{{0, 0, 0}, {2, 0, 0}, {2, 1, 0}, {0, 1, 0}}
	for i in 0 ..< 4 {
		for k in 0 ..< 6 do buf_u16(&c, 0x140 + i*12 + k*2, edges[i][k])
		buf_f32(&c, 0x180 + i*16, f32(pts[i][0]))
		buf_f32(&c, 0x180 + i*16 + 4, f32(pts[i][1]))
		buf_f32(&c, 0x180 + i*16 + 8, f32(pts[i][2]))
	}
	return c, pts
}

@(test)
test_half_edges_return_outward_fan :: proc(t: ^testing.T) {
	c, pts := make_quad_cache()
	defer cache_close(&c)
	tris := make([dynamic]Tri, context.temp_allocator)
	err := collision_triangles(&c, 0, &tris)
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(tris), 2)
	testing.expect_value(t, tris[0], Tri{pts[0], pts[1], pts[2]})
	testing.expect_value(t, tris[1], Tri{pts[0], pts[2], pts[3]})
}

@(test)
test_broken_edge_ownership_fails :: proc(t: ^testing.T) {
	c, _ := make_quad_cache()
	defer cache_close(&c)
	buf_u16(&c, 0x140 + 8, 2); buf_u16(&c, 0x140 + 10, 3)
	tris := make([dynamic]Tri, context.temp_allocator)
	err := collision_triangles(&c, 0, &tris)
	testing.expect(t, strings.contains(err, "edge ring"))
}

@(test)
test_instance_scale_basis_and_translation :: proc(t: ^testing.T) {
	c, _ := make_quad_cache()
	defer cache_close(&c)
	m, err := collision_mesh_cache(&c, 0, nil, nil, context.temp_allocator)
	testing.expect_value(t, err, "")
	tris := make([dynamic]Tri, context.temp_allocator)
	mat := [13]f64{2, 0, 1, 0, -1, 0, 0, 0, 0, 1, 4, 7, 12}
	emit_mesh(&m, &tris, true, mat)
	testing.expect_value(t, tris[0], Tri{{4, 7, 12}, {4, 11, 12}, {2, 11, 12}})
}

@(test)
test_surface_flags :: proc(t: ^testing.T) {
	c, pts := make_quad_cache()
	defer cache_close(&c)
	tris := make([dynamic]Tri, context.temp_allocator)
	for fl in ([2]u8{8, 16}) {
		c.data[0x10A] = fl
		clear(&tris)
		_ = collision_triangles(&c, 0, &tris)
		testing.expect_value(t, len(tris), 0)
	}
	c.data[0x10A] = 3
	clear(&tris)
	_ = collision_triangles(&c, 0, &tris)
	testing.expect_value(t, tris[0], Tri{pts[0], pts[1], pts[2]})

	c.data[0x10A] = 64
	clear(&tris)
	_ = collision_triangles(&c, 0, &tris)
	testing.expect_value(t, tris[0], Tri{pts[0], pts[2], pts[1]})
}

@(test)
test_fixup_into_deflated_page :: proc(t: ^testing.T) {
	c := make_buffer(0x2000)
	defer cache_close(&c)
	append(&c.tags, Tag{true, 0, "zone", "zone", 0}, Tag{true, 1, "play", "play", 0x200}, Tag{true, 2, "sbsp", "fixture", 0})
	entry, control := 0x300, 0x500
	buf_add_block(&c, 0x58, 1, entry)
	buf_u32(&c, entry + 12, 2)
	buf_u16(&c, entry + 0x10, 0x1234)
	buf_u32(&c, entry + 0x14, 2); buf_u32(&c, entry + 0x18, 12)
	buf_u32(&c, entry + 0x24, 1 << 29)
	buf_add_block(&c, entry + 0x28, 1, 0x410)
	buf_u32(&c, 0x410, 4); buf_u32(&c, 0x414, (2 << 29) + 3)
	buf_u32(&c, 0x13C, 14)
	buf_u32(&c, 0x148, c.base + u32(control))
	buf_u32(&c, control + 2, 2); buf_u32(&c, control + 6, 0); buf_u32(&c, control + 10, 0)
	buf_add_block(&c, 0x230, 1, 0x550)
	buf_i16(&c, 0x550, 0); buf_i16(&c, 0x552, -1); buf_i32(&c, 0x554, 2); buf_i32(&c, 0x558, -1)
	buf_add_block(&c, 0x218, 1, 0x600)
	// Raw deflate stored block (BFINAL=1, BTYPE=00) of "DEF01234567" (len=11)
	raw := "DEF01234567"
	deflated := make([dynamic]u8, context.temp_allocator)
	l := u16(len(raw)); nl := ~l
	append(&deflated, 0x01, u8(l & 0xff), u8(l >> 8), u8(nl & 0xff), u8(nl >> 8))
	for i in 0 ..< len(raw) do append(&deflated, raw[i])
	c.data[0x603] = 0
	buf_i16(&c, 0x604, -1)
	buf_u32(&c, 0x608, 0x800); buf_u32(&c, 0x60C, u32(len(deflated))); buf_u32(&c, 0x610, u32(len(raw)))
	copy(c.data[0x800 : 0x800 + len(deflated)], deflated[:])

	tmp_path := "/tmp/h3_navmesh_test_fixture.map"
	_ = os.write_entire_file(tmp_path, c.data)
	defer _ = os.remove(tmp_path)
	c.path = tmp_path

	res, err := resource_open(&c, c.tags[2], 0x12340000)
	testing.expect_value(t, err, "")
	defer resource_destroy(&res)
	offs, berr := resource_block(&res, res.root, 1, context.temp_allocator)
	testing.expect_value(t, berr, "")
	got := [2]u8{res.data[offs[0]], res.data[offs[1]]}
	testing.expect_value(t, string(got[:]), "23")
	_, oerr := resource_block(&res, res.root, 20, context.temp_allocator)
	testing.expect(t, strings.contains(oerr, "outside its arena"))
}

@(test)
test_startup_turret_requires_projectiles_and_literal_range :: proc(t: ^testing.T) {
	c := make_buffer(0x4000)
	defer cache_close(&c)
	script, syntax, name, vehicle, palette, volume := 0x600, 0x680, 0x800, 0x840, 0xA00, 0xA40
	buf_add_block(&c, 0x3F4, 1, script)
	buf_add_block(&c, 0x4A4, 7, syntax)
	buf_add_block(&c, 0xB0, 1, name)
	buf_add_block(&c, 0xEC, 1, vehicle)
	buf_add_block(&c, 0xF8, 1, palette)
	buf_add_block(&c, 0x260, 1, volume)
	buf_u16(&c, syntax + 6, 8)
	buf_u32(&c, syntax + 16, 1)
	buf_u16(&c, syntax + 24 + 2, 0x3B9)
	for i in 1 ..< 7 {
		buf_u16(&c, syntax + i*24 + 6, 9)
		buf_u32(&c, syntax + i*24 + 8, u32(i + 1) if i < 6 else 0xFFFFFFFF)
	}
	buf_f32(&c, syntax + 4*24 + 16, 12.0)
	buf_i16(&c, name + 32, 1); buf_i16(&c, name + 34, 0)
	buf_f32(&c, vehicle + 8, 1); buf_f32(&c, vehicle + 12, 2); buf_f32(&c, vehicle + 16, 3)
	buf_i16(&c, volume + 4, -1)
	append(&c.tags, Tag{true, 0, "vehi", "vehi", 0xC00}, Tag{true, 1, "weap", "weap", 0x1000}, Tag{true, 2, "hlmt", "hlmt", 0x1800}, Tag{true, 3, "proj", "proj", 0x2000})
	buf_u32(&c, 0xC00 + 0x34 + 12, 2)
	buf_add_block(&c, 0xC00 + 0x294, 1, 0x2400)
	buf_u32(&c, 0x240C, 1)
	buf_add_block(&c, 0x1000 + 0x45C, 1, 0x2800)
	buf_u32(&c, 0x2800 + 0x98 + 12, 3)
	buf_u32(&c, 0x1800 + 12, 0xFFFFFFFF)

	hz := make([dynamic]TurretHazard, context.temp_allocator)
	err := turret_hazards(&c, 0, &hz)
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(hz), 1)
	testing.expect_value(t, hz[0].origin, Vec3{1, 2, 3})
	testing.expect_value(t, hz[0].minimum, 12.0)

	buf_u16(&c, script + 32, 1)
	clear(&hz)
	_ = turret_hazards(&c, 0, &hz)
	testing.expect_value(t, len(hz), 0)

	buf_u16(&c, script + 32, 0)
	buf_u32(&c, 0x2800 + 0x98 + 12, 0xFFFFFFFF)
	clear(&hz)
	_ = turret_hazards(&c, 0, &hz)
	testing.expect_value(t, len(hz), 0)
}

@(test)
test_teleporter_channels_directions_and_engine_masks :: proc(t: ^testing.T) {
	a, b, cv, d, e := Vec3{0, 1, 0}, Vec3{1, 1, 0}, Vec3{2, 1, 0}, Vec3{3, 1, 0}, Vec3{4, 1, 0}
	ports := make(map[u8][dynamic]PortEntry, 2, context.temp_allocator)
	ch0 := make([dynamic]PortEntry, context.temp_allocator)
	append(&ch0, PortEntry{10, a, 3}, PortEntry{11, b, 1}, PortEntry{9, cv, 2}, PortEntry{9, d, 2})
	ch1 := make([dynamic]PortEntry, context.temp_allocator)
	append(&ch1, PortEntry{11, e, 3})
	ports[0] = ch0
	ports[1] = ch1

	out := make([dynamic]TeleportPair, context.temp_allocator)
	pair_teleports(ports, &out)
	testing.expect_value(t, len(out), 5)
	testing.expect_value(t, out[0], TeleportPair{a, b})
	testing.expect_value(t, out[1], TeleportPair{a, cv})
	testing.expect_value(t, out[2], TeleportPair{a, d})
	testing.expect_value(t, out[3], TeleportPair{cv, d})
	testing.expect_value(t, out[4], TeleportPair{d, cv})
}

@(test)
test_pose_uses_interleaved_rotation_translation_values :: proc(t: ^testing.T) {
	c := make_buffer()
	defer cache_close(&c)
	buf_add_block(&c, 0x24, 1, 0x100)
	buf_u16(&c, 0x100, 2)
	buf_add_block(&c, 0x104, 1, 0x140)
	buf_add_block(&c, 0x110, 7, 0x150)
	c.data[0x140] = 0b0110
	vals := [7]i16{0, 32767, 0, 0, 0, 32767, 0}
	for v, i in vals do buf_i16(&c, 0x150 + i*2, v)
	buf_i16(&c, 0x204, -1); buf_i16(&c, 0x264, 0)
	buf_f32(&c, 0x218 + 12, 1); buf_f32(&c, 0x278 + 12, 1)
	buf_f32(&c, 0x26C, 3)

	pose := scenario_pose(&c, 0, 2, context.temp_allocator)
	frames := node_frames(&c, {0x200, 0x260}, pose, context.temp_allocator)
	testing.expect_value(t, frames[0].origin, Vec3{0, 15, 0})
	testing.expect_value(t, frame_point(frames[1], {1, 0, 0}), Vec3{2, 15, 0})
}

@(test)
test_sliding_machine_uses_last_key_on_flagged_nodes :: proc(t: ^testing.T) {
	data := make([]u8, 128, context.temp_allocator)
	endian.put_u32(data[0x0C:0x10], .Big, 0x30)
	endian.put_u32(data[0x24:0x28], .Big, 0x40)
	endian.put_u32(data[0x30:0x34], .Big, 2)
	endian.put_u32(data[0x34:0x38], .Big, (2 << 12) + 1)
	fs := [9]f32{0.2, 0, 0, -1.1, 0, 0, -2.2, 0, 0}
	for v, i in fs do endian.put_f32(data[0x40 + i*4 : 0x44 + i*4], .Big, v)
	endian.put_u32(data[116:120], .Big, (1 << 1) | (1 << 3))
	keys, err := final_translation_keys(data, 4, 112, context.temp_allocator)
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(keys), 2)
	testing.expect_value(t, keys[0].node, 1)
	testing.expect_value(t, keys[1].node, 3)
	testing.expect(t, math.abs(keys[0].delta[0] - (-1.1)) < 1e-5)
	testing.expect(t, math.abs(keys[1].delta[0] - (-2.2)) < 1e-5)
}

@(test)
test_launch_marker_forward_and_placement_transform :: proc(t: ^testing.T) {
	s := math.sqrt(f64(0.5))
	fr := Frame{axes = rotation_from_quat({0, -s, 0, s}), origin = {1, 0, 0}}
	c := make_buffer()
	defer cache_close(&c)
	buf_f32(&c, 8, 4); buf_f32(&c, 12, 5); buf_f32(&c, 16, 6)
	buf_f32(&c, 20, f32(math.PI / 2.0))
	buf_f32(&c, 32, 2)
	mk := frame_compose(world_frame(&c, 0), fr)
	testing.expect(t, math.abs(mk.origin[0] - 4.0) < 1e-5)
	testing.expect(t, math.abs(mk.origin[1] - 7.0) < 1e-5)
	testing.expect(t, math.abs(mk.origin[2] - 6.0) < 1e-5)
	testing.expect(t, math.abs(mk.axes[0][2] - 2.0) < 1e-5)
	step := force_step({0, 0, 1}, 30, 5, 1.0 / 30.0, {0, 0, 4.8})
	testing.expect(t, math.abs(step[2] - 0.2) < 1e-9)
}

@(test)
test_capsule_phantom_tests_distance_to_capped_segment :: proc(t: ^testing.T) {
	v := ForceVolume{
		marker = identity_frame(),
		has_capsule = true,
		capsule = Capsule{{0, 0, 0}, {0, 0, 2}, 4, 1},
	}
	testing.expect(t, volume_contains(v, {1.1, 0, 2}, 0.15))
	testing.expect(t, !volume_contains(v, {0, 0, 3.5}, 0.15))
}
