package navmesh

// Read-only Xbox 360 v11 cache addressing.

import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:strings"

Tag :: struct {
	valid:  bool,
	index:  int,
	group:  string,
	name:   string,
	offset: int,
}

Cache :: struct {
	path:           string,
	data:           []u8,
	owns_data:      bool,
	base:           u32,
	tag_file:       u32,
	tag_size:       u32,
	string_indices: u32,
	string_data:    u32,
	tags:           [dynamic]Tag,
}

cache_open :: proc(path: string, allocator := context.allocator) -> (Cache, string) {
	data, err := os.read_entire_file(path, allocator)
	if err != nil {
		return {}, fmt.tprintf("cannot read %s: %v", path, err)
	}
	c := Cache{path = strings.clone(path, allocator), data = data, owns_data = true}
	if rerr := cache_read_index(&c, allocator); rerr != "" {
		cache_close(&c)
		return {}, rerr
	}
	return c, ""
}

cache_close :: proc(c: ^Cache) {
	if c.owns_data && len(c.data) > 0 {
		delete(c.data)
		c.data = nil
	}
	delete(c.tags)
}

cache_u32 :: proc(c: ^Cache, off: int) -> u32 {
	v, _ := endian.get_u32(c.data[off : off + 4], .Big)
	return v
}

cache_i32 :: proc(c: ^Cache, off: int) -> i32 {
	v, _ := endian.get_i32(c.data[off : off + 4], .Big)
	return v
}

cache_u16 :: proc(c: ^Cache, off: int) -> u16 {
	v, _ := endian.get_u16(c.data[off : off + 2], .Big)
	return v
}

cache_i16 :: proc(c: ^Cache, off: int) -> i16 {
	v, _ := endian.get_i16(c.data[off : off + 2], .Big)
	return v
}

cache_f32 :: proc(c: ^Cache, off: int) -> f32 {
	v, _ := endian.get_f32(c.data[off : off + 4], .Big)
	return v
}

cache_xyz :: proc(c: ^Cache, off: int) -> [3]f64 {
	return {
		f64(cache_f32(c, off)),
		f64(cache_f32(c, off + 4)),
		f64(cache_f32(c, off + 8)),
	}
}

cache_offset :: proc(c: ^Cache, va: u32, size := 1) -> (int, string) {
	if va < c.base || size < 0 {
		return 0, fmt.tprintf("%s: tag VA 0x%x length %d outside section", c.path, va, size)
	}
	rel := u64(va - c.base)
	if rel + u64(size) > u64(c.tag_size) {
		return 0, fmt.tprintf("%s: tag VA 0x%x length %d outside section", c.path, va, size)
	}
	return int(u64(c.tag_file) + rel), ""
}

cache_block :: proc(c: ^Cache, field: int, stride: int, allocator := context.temp_allocator) -> ([]int, string) {
	count := int(cache_i32(c, field))
	if count <= 0 do return nil, ""
	size := count * stride
	start, err := cache_offset(c, cache_u32(c, field + 4), size)
	if err != "" do return nil, err
	out := make([]int, count, allocator)
	for i in 0 ..< count {
		out[i] = start + i * stride
	}
	return out, ""
}

cache_ref :: proc(c: ^Cache, field: int) -> (Tag, bool) {
	datum := cache_u32(c, field + 12)
	if datum == 0xFFFFFFFF do return {}, false
	idx := int(datum & 0xFFFF)
	if idx >= len(c.tags) || !c.tags[idx].valid do return {}, false
	return c.tags[idx], true
}

cache_group :: proc(c: ^Cache, code: string, allocator := context.temp_allocator) -> []Tag {
	out := make([dynamic]Tag, 0, 4, allocator)
	for t in c.tags {
		if t.valid && t.group == code do append(&out, t)
	}
	return out[:]
}

cache_string :: proc(c: ^Cache, start, end: int) -> (string, string) {
	if start < 0 || start >= end || end > len(c.data) {
		return "", "unterminated cache string"
	}
	for p := start; p < end; p += 1 {
		if c.data[p] == 0 {
			return string(c.data[start:p]), ""
		}
	}
	return "", "unterminated cache string"
}

cache_sid :: proc(c: ^Cache, value: u32) -> string {
	STARTS := [9]u32{0, 0x4B7, 0xA7D, 0xB0F, 0xBAF, 0xB63, 0xBBF, 0xBF0, 0xC04}
	group := (value >> 16) & 255
	index := value & 65535
	if value == 0 || group >= len(STARTS) do return ""
	if group != 0 {
		index += STARTS[group]
	} else if index >= 0x4B7 {
		index += 0xC11 - 0x4B7
	}
	if index >= cache_u32(c, 0x158) do return ""
	off := cache_u32(c, int(c.string_indices) + int(index) * 4)
	if off == 0xFFFFFFFF do return ""
	s, _ := cache_string(c, int(c.string_data) + int(off), int(c.string_data) + int(cache_u32(c, 0x15C)))
	return s
}

cache_read_index :: proc(c: ^Cache, allocator := context.allocator) -> string {
	if len(c.data) < 0x3000 || string(c.data[:8]) != "head\x00\x00\x00\x0b" {
		return fmt.tprintf("%s: expected a big-endian v11 cache", c.path)
	}
	c.base = cache_u32(c, 0x2E8)
	c.tag_file = cache_u32(c, 0x48C) + cache_u32(c, 0x474)
	c.tag_size = cache_u32(c, 0x490)
	if u64(c.tag_file) + u64(c.tag_size) > u64(len(c.data)) {
		return "truncated tag section"
	}
	header, err := cache_offset(c, cache_u32(c, 0x10), 40)
	if err != "" do return err
	if string(c.data[header + 36 : header + 40]) != "tags" {
		return "invalid tag index"
	}
	group_count := cache_u32(c, header)
	groups, err_g := cache_offset(c, cache_u32(c, header + 4), int(group_count) * 16)
	if err_g != "" do return err_g
	count := cache_u32(c, header + 8)
	entries, err_e := cache_offset(c, cache_u32(c, header + 12), int(count) * 8)
	if err_e != "" do return err_e
	if count != cache_u32(c, 0x2B4) {
		return "tag name count differs from index"
	}
	mask := cache_u32(c, 0x46C)
	indices := cache_u32(c, 0x2C0) + mask
	names := cache_u32(c, 0x2B8) + mask
	names_end := names + cache_u32(c, 0x2BC)
	c.string_indices = cache_u32(c, 0x160) + mask
	c.string_data = cache_u32(c, 0x164) + mask

	c.tags = make([dynamic]Tag, int(count), allocator)
	for i := 0; i < int(count); i += 1 {
		entry := entries + 8 * i
		gid := cache_i16(c, entry)
		va := cache_u32(c, entry + 4)
		if gid < 0 || va == 0 {
			c.tags[i] = Tag{valid = false}
			continue
		}
		if u32(gid) >= group_count do return "invalid tag group"
		g := groups + 16 * int(gid)
		grp := strings.clone(string(c.data[g : g + 4]), allocator)
		off := cache_u32(c, int(indices) + 4 * i)
		name := ""
		if off != 0xFFFFFFFF {
			s, serr := cache_string(c, int(names) + int(off), int(names_end))
			if serr != "" do return serr
			name = strings.clone(s, allocator)
		}
		tag_off, terr := cache_offset(c, va, 1)
		if terr != "" do return terr
		c.tags[i] = Tag{valid = true, index = i, group = grp, name = name, offset = tag_off}
	}
	return ""
}
