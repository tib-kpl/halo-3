package navmesh

// Retail BSP collision polygons, instanced geometry and structure design boundaries.

import "core:encoding/endian"
import "core:fmt"
import "core:math"
import "core:strings"

Vec3 :: [3]f64
Tri :: [3]Vec3

CollFace :: struct {
	i, j, k:  int,
	obstacle: bool,
}

CollMesh :: struct {
	vertices: [dynamic]Vec3,
	faces:    [dynamic]CollFace,
}

coll_mesh_destroy :: proc(m: ^CollMesh) {
	delete(m.vertices)
	delete(m.faces)
}

@(private)
read_be_f32 :: proc(data: []u8, off: int) -> f64 {
	v, _ := endian.get_f32(data[off : off + 4], .Big)
	return f64(v)
}

@(private)
read_be_u16 :: proc(data: []u8, off: int) -> u16 {
	v, _ := endian.get_u16(data[off : off + 2], .Big)
	return v
}

@(private)
read_be_i16 :: proc(data: []u8, off: int) -> i16 {
	v, _ := endian.get_i16(data[off : off + 2], .Big)
	return v
}

@(private)
read_be_u32 :: proc(data: []u8, off: int) -> u32 {
	v, _ := endian.get_u32(data[off : off + 4], .Big)
	return v
}

collision_mesh_from_blocks :: proc(
	data: []u8,
	vert_offs, edge_offs, surf_offs: []int,
	skipped: map[int]bool,
	no_floor: map[int]bool,
	allocator := context.allocator,
) -> (CollMesh, string) {
	verts := make([dynamic]Vec3, 0, len(vert_offs), allocator)
	for off in vert_offs {
		v := Vec3{read_be_f32(data, off), read_be_f32(data, off + 4), read_be_f32(data, off + 8)}
		if math.is_nan(v[0]) || math.is_inf(v[0], 0) || math.is_nan(v[1]) || math.is_inf(v[1], 0) || math.is_nan(v[2]) || math.is_inf(v[2], 0) {
			delete(verts)
			return {}, "non-finite collision vertex"
		}
		append(&verts, v)
	}

	Edge :: [6]u16
	edges := make([]Edge, len(edge_offs), context.temp_allocator)
	for off, ei in edge_offs {
		for k in 0 ..< 6 {
			edges[ei][k] = read_be_u16(data, off + k * 2)
		}
	}

	faces := make([dynamic]CollFace, 0, len(surf_offs) * 2, allocator)
	for off, index in surf_offs {
		first := int(read_be_u16(data, off + 2))
		material := int(read_be_i16(data, off + 4))
		flags := data[off + 10]
		if (flags & (0x08 | 0x10)) != 0 || skipped[material] {
			continue
		}
		ring: [8]int
		ring_len := 0
		edge_idx := first
		for {
			if edge_idx >= len(edges) {
				delete(verts); delete(faces)
				return {}, fmt.tprintf("invalid edge ring on collision surface %d", index)
			}
			edge := edges[edge_idx]
			side := 1 if int(edge[5]) == index else 0
			if int(edge[4 + side]) != index || ring_len >= 8 {
				delete(verts); delete(faces)
				return {}, fmt.tprintf("invalid edge ring on collision surface %d", index)
			}
			ring[ring_len] = int(edge[side])
			ring_len += 1
			edge_idx = int(edge[side + 2])
			if edge_idx == first do break
		}
		obstacle := ((flags & 0x40) != 0) || no_floor[material]
		for r := 1; r + 1 < ring_len; r += 1 {
			append(&faces, CollFace{ring[0], ring[r], ring[r + 1], obstacle})
		}
	}
	return CollMesh{vertices = verts, faces = faces}, ""
}

collision_mesh_cache :: proc(c: ^Cache, bsp: int, skipped: map[int]bool = nil, no_floor: map[int]bool = nil, allocator := context.allocator) -> (CollMesh, string) {
	vo, e1 := cache_block(c, bsp + 0x54, 16, context.temp_allocator)
	if e1 != "" do return {}, e1
	eo, e2 := cache_block(c, bsp + 0x48, 12, context.temp_allocator)
	if e2 != "" do return {}, e2
	so, e3 := cache_block(c, bsp + 0x3C, 12, context.temp_allocator)
	if e3 != "" do return {}, e3
	return collision_mesh_from_blocks(c.data, vo, eo, so, skipped, no_floor, allocator)
}

collision_mesh_res :: proc(r: ^Resource, bsp: int, skipped: map[int]bool = nil, no_floor: map[int]bool = nil, allocator := context.allocator) -> (CollMesh, string) {
	vo, e1 := resource_block(r, bsp + 0x54, 16, context.temp_allocator)
	if e1 != "" do return {}, e1
	eo, e2 := resource_block(r, bsp + 0x48, 12, context.temp_allocator)
	if e2 != "" do return {}, e2
	so, e3 := resource_block(r, bsp + 0x3C, 12, context.temp_allocator)
	if e3 != "" do return {}, e3
	return collision_mesh_from_blocks(r.data[:], vo, eo, so, skipped, no_floor, allocator)
}

transform_vertex :: proc(v: Vec3, m: [13]f64) -> Vec3 {
	s := m[0]
	return {
		m[10] + s * (m[1]*v[0] + m[4]*v[1] + m[7]*v[2]),
		m[11] + s * (m[2]*v[0] + m[5]*v[1] + m[8]*v[2]),
		m[12] + s * (m[3]*v[0] + m[6]*v[1] + m[9]*v[2]),
	}
}

emit_mesh :: proc(mesh: ^CollMesh, out: ^[dynamic]Tri, has_matrix := false, mat: [13]f64 = {}) {
	verts := mesh.vertices[:]
	tverts: []Vec3
	if has_matrix {
		tverts = make([]Vec3, len(verts), context.temp_allocator)
		for v, i in verts do tverts[i] = transform_vertex(v, mat)
		verts = tverts
	}
	for f in mesh.faces {
		a, b, c := verts[f.i], verts[f.j], verts[f.k]
		if f.obstacle {
			if (b[0] - a[0]) * (c[1] - a[1]) > (c[0] - a[0]) * (b[1] - a[1]) {
				b, c = c, b
			}
		}
		append(out, Tri{a, b, c})
	}
}

collision_triangles :: proc(c: ^Cache, bsp_off: int, out: ^[dynamic]Tri) -> string {
	m, err := collision_mesh_cache(c, bsp_off, nil, nil, context.temp_allocator)
	if err != "" do return err
	emit_mesh(&m, out)
	return ""
}

bsp_materials :: proc(c: ^Cache, bsp: int) -> (map[int]bool, map[int]bool, string) {
	skipped := make(map[int]bool, 16, context.temp_allocator)
	no_floor := make(map[int]bool, 16, context.temp_allocator)
	no_floor[-1] = true
	mats, err := cache_block(c, bsp + 0x24, 0x18, context.temp_allocator)
	if err != "" do return skipped, no_floor, err
	for field, idx in mats {
		shader, ok_s := cache_ref(c, field)
		name := ""
		if ok_s {
			n := shader.name
			if sep := strings.last_index_byte(n, '\\'); sep >= 0 do n = n[sep + 1:]
			name = strings.to_lower(n, context.temp_allocator)
		}
		if (cache_u16(c, field + 0x16) & 1) != 0 || name == "sky" || name == "+sky" || name == "+seamsealer" {
			skipped[idx] = true
		}
		if !ok_s {
			no_floor[idx] = true
		}
	}
	return skipped, no_floor, ""
}

collision_extract :: proc(c: ^Cache, out: ^[dynamic]Tri) -> string {
	scnrs := cache_group(c, "scnr", context.temp_allocator)
	if len(scnrs) != 1 do return "expected single scnr tag"
	entries, err := cache_block(c, scnrs[0].offset + 0x14, 0x6C, context.temp_allocator)
	if err != "" do return err

	for entry in entries {
		tag, ok_t := cache_ref(c, entry)
		if !ok_t || tag.group != "sbsp" do return "missing scenario structure BSP"
		bsp := tag.offset
		res, rerr := resource_open(c, tag, cache_u32(c, bsp + 0x37C))
		if rerr != "" do return rerr
		defer resource_destroy(&res)

		skipped, no_floor, merr := bsp_materials(c, bsp)
		if merr != "" do return merr

		bases, berr := resource_block(&res, res.root, 0x60, context.temp_allocator)
		if berr != "" do return berr
		for base in bases {
			m, cmerr := collision_mesh_res(&res, base, skipped, no_floor, context.temp_allocator)
			if cmerr != "" do return cmerr
			emit_mesh(&m, out)
		}

		defs, derr := resource_block(&res, res.root + 12, 0xB8, context.temp_allocator)
		if derr != "" do return derr
		meshes := make(map[int]CollMesh, 64, context.temp_allocator)

		places, perr := cache_block(c, bsp + 0x1B0, 0x78, context.temp_allocator)
		if perr != "" do return perr
		for pl in places {
			if (cache_u16(c, pl + 0x36) & 2) != 0 || cache_u32(c, pl + 0x60) == 0 {
				continue
			}
			idx := int(cache_i16(c, pl + 0x34))
			if idx < 0 || idx >= len(defs) do return "invalid instanced collision definition"
			if read_be_u32(res.data[:], defs[idx] + 0x80) == 0 do continue
			mesh, ok_m := meshes[idx]
			if !ok_m {
				cm, cmerr := collision_mesh_res(&res, defs[idx] + 0x14, skipped, no_floor, context.temp_allocator)
				if cmerr != "" do return cmerr
				meshes[idx] = cm
				mesh = cm
			}
			mat: [13]f64
			for k in 0 ..< 13 do mat[k] = f64(cache_f32(c, pl + k * 4))
			emit_mesh(&mesh, out, true, mat)
		}
	}
	return ""
}

collision_barriers :: proc(c: ^Cache, out: ^[dynamic]Tri) -> string {
	scnrs := cache_group(c, "scnr", context.temp_allocator)
	if len(scnrs) != 1 do return "expected single scnr tag"
	cfields, err := cache_block(c, scnrs[0].offset + 0x23C, 12, context.temp_allocator)
	if err != "" do return err
	ceiling_flags := make(map[u32]u16, len(cfields), context.temp_allocator)
	for f in cfields {
		ceiling_flags[cache_u32(c, f + 4)] = cache_u16(c, f)
	}
	entries, eerr := cache_block(c, scnrs[0].offset + 0x14, 0x6C, context.temp_allocator)
	if eerr != "" do return eerr
	for entry in entries {
		design, ok_d := cache_ref(c, entry + 16)
		if !ok_d do continue
		groups, gerr := cache_block(c, design.offset + 0x10, 0x14, context.temp_allocator)
		if gerr != "" do return gerr
		for grp in groups {
			name := cache_u32(c, grp)
			kind := cache_u16(c, grp + 4)
			cflags, exists := ceiling_flags[name]
			if !exists || (kind == 0 && (cflags & 1) != 0) do continue
			tris, terr := cache_block(c, grp + 8, 0x44, context.temp_allocator)
			if terr != "" do return terr
			for t in tris {
				append(out, Tri{cache_xyz(c, t + 0x20), cache_xyz(c, t + 0x2C), cache_xyz(c, t + 0x38)})
			}
		}
	}
	return ""
}
