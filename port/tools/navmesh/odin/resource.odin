package navmesh

// Read a retail Gen3 resource's control data and its pageable block fixups.

import "core:bytes"
import "core:compress/zlib"
import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

RESOURCE_MASK :: u32(0x1FFFFFFF)

ArenaSpan :: struct {
	start: int,
	size:  int,
}

Resource :: struct {
	data:   [dynamic]u8,
	arenas: map[u32]ArenaSpan,
	root:   int,
	fixups: map[u32]u32,
}

resource_destroy :: proc(r: ^Resource) {
	delete(r.data)
	delete(r.arenas)
	delete(r.fixups)
}

resource_u32 :: proc(r: ^Resource, off: int) -> u32 {
	v, _ := endian.get_u32(r.data[off : off + 4], .Big)
	return v
}

resource_block :: proc(r: ^Resource, field: int, stride: int, allocator := context.temp_allocator) -> ([]int, string) {
	count := int(resource_u32(r, field))
	if count == 0 do return nil, ""
	ptr, ok_f := r.fixups[u32(field + 4)]
	if !ok_f do return nil, "missing resource block fixup"
	span, ok_a := r.arenas[ptr >> 29]
	if !ok_a do return nil, "missing resource arena"
	offset := int(ptr & RESOURCE_MASK)
	if offset + count * stride > span.size {
		return nil, "resource block outside its arena"
	}
	out := make([]int, count, allocator)
	for i in 0 ..< count {
		out[i] = span.start + offset + i * stride
	}
	return out, ""
}

read_page :: proc(c: ^Cache, layout: int, index: int, allocator := context.temp_allocator) -> ([]u8, string) {
	pages, perr := cache_block(c, layout + 0x18, 0x58, context.temp_allocator)
	if perr != "" || index < 0 || index >= len(pages) do return nil, "invalid resource page index"
	page := pages[index]
	codec := i8(c.data[page + 3])
	shared := cache_i16(c, page + 4)
	address := cache_u32(c, page + 8)
	compressed := cache_u32(c, page + 12)
	size := cache_u32(c, page + 16)

	source := c.path
	section_offset := cache_i32(c, 0x470)
	if shared >= 0 {
		infos, ierr := cache_block(c, layout + 0x0C, 0x108, context.temp_allocator)
		if ierr != "" || int(shared) >= len(infos) do return nil, "invalid shared resource file index"
		info := infos[shared]
		raw_name := c.data[info : info + 0x100]
		end := 0
		for end < len(raw_name) && raw_name[end] != 0 do end += 1
		wname := string(raw_name[:end])
		// PureWindowsPath(wname).name
		base_name := wname
		if sep := strings.last_index_any(wname, "\\/"); sep >= 0 {
			base_name = wname[sep + 1:]
		}
		dir := filepath.dir(c.path)
		joined, _ := filepath.join({dir, base_name}, context.temp_allocator)
		source = joined

		sf, serr := os.open(source, {.Read})
		if serr != nil do return nil, fmt.tprintf("%s: cannot open shared cache: %v", source, serr)
		defer os.close(sf)
		sec_buf: [4]u8
		_, _ = os.read_at(sf, sec_buf[:], 0x470)
		sv, _ := endian.get_i32(sec_buf[:], .Big)
		section_offset = sv
		if (cache_u16(c, info + 0x102) & 1) == 0 {
			section_offset = i32(cache_u32(c, info + 0x104))
		}
	}

	sf, serr := os.open(source, {.Read})
	if serr != nil do return nil, fmt.tprintf("%s: cannot open cache for page %d: %v", source, index, serr)
	defer os.close(sf)

	raw := make([]u8, int(compressed), context.temp_allocator)
	nread, rerr := os.read_at(sf, raw, i64(section_offset) + i64(address))
	if rerr != nil || u32(nread) != compressed {
		return nil, fmt.tprintf("%s: truncated page %d", source, index)
	}

	result: []u8
	if codec == -1 {
		result = make([]u8, len(raw), allocator)
		copy(result, raw)
	} else if codec == 0 {
		buf: bytes.Buffer
		bytes.buffer_init_allocator(&buf, 0, int(size), allocator)
		zerr := zlib.inflate_from_byte_array(raw, &buf, raw = true, expected_output_size = int(size))
		if zerr != nil {
			bytes.buffer_destroy(&buf)
			return nil, fmt.tprintf("%s: zlib inflate failed on page %d: %v", source, index, zerr)
		}
		result = bytes.buffer_to_bytes(&buf)
	} else {
		return nil, fmt.tprintf("%s: unknown resource compression codec %d", source, codec)
	}

	if u32(len(result)) != size {
		return nil, fmt.tprintf("%s: decompressed size mismatch for page %d (%d != %d)", source, index, len(result), size)
	}
	return result, ""
}

resource_open :: proc(c: ^Cache, tag: Tag, handle: u32, allocator := context.allocator) -> (Resource, string) {
	zones := cache_group(c, "zone", context.temp_allocator)
	plays := cache_group(c, "play", context.temp_allocator)
	if len(zones) == 0 || len(plays) == 0 do return {}, "missing zone or play tag"
	zone := zones[0].offset
	layout := plays[0].offset

	entries, eerr := cache_block(c, zone + 0x58, 0x40, context.temp_allocator)
	if eerr != "" do return {}, eerr
	idx := int(handle & 0xFFFF)
	if idx >= len(entries) do return {}, "resource handle out of range"
	entry := entries[idx]
	ref_tag, ok_ref := cache_ref(c, entry)
	if cache_u16(c, entry + 0x10) != u16(handle >> 16) || !ok_ref || ref_tag.index != tag.index {
		return {}, fmt.tprintf("%s: mismatched resource handle 0x%x", tag.name, handle)
	}

	start_rel := cache_u32(c, entry + 0x14)
	size := cache_u32(c, entry + 0x18)
	if u64(start_rel) + u64(size) > u64(cache_u32(c, zone + 0x13C)) {
		return {}, "resource control data exceeds the zone fixup buffer"
	}
	start, serr := cache_offset(c, cache_u32(c, zone + 0x148) + start_rel, int(size))
	if serr != "" do return {}, serr

	r := Resource{
		data = make([dynamic]u8, int(size), allocator),
		arenas = make(map[u32]ArenaSpan, 4, allocator),
		fixups = make(map[u32]u32, 32, allocator),
	}
	copy(r.data[:], c.data[start : start + int(size)])
	r.arenas[1] = ArenaSpan{0, int(size)}

	root_raw := cache_u32(c, entry + 0x24)
	if (root_raw >> 29) != 1 || (root_raw & RESOURCE_MASK) >= size {
		resource_destroy(&r)
		return {}, "invalid resource root"
	}
	r.root = int(root_raw & RESOURCE_MASK)

	fblock, ferr := cache_block(c, entry + 0x28, 8, context.temp_allocator)
	if ferr != "" {
		resource_destroy(&r)
		return {}, ferr
	}
	has_arena: [4]bool
	for off in fblock {
		k := cache_u32(c, off)
		v := cache_u32(c, off + 4)
		r.fixups[k] = v
		kind := v >> 29
		if kind < 1 || kind > 3 {
			resource_destroy(&r)
			return {}, "unsupported collision fixup type"
		}
		has_arena[kind] = true
	}

	seg_idx := int(cache_i16(c, entry + 0x22))
	segs, seg_err := cache_block(c, layout + 0x30, 16, context.temp_allocator)
	for arena := u32(2); arena <= 3; arena += 1 {
		if !has_arena[arena] do continue
		if seg_err != "" || seg_idx < 0 || seg_idx >= len(segs) {
			resource_destroy(&r)
			return {}, "missing resource segment"
		}
		seg := segs[seg_idx]
		page_idx := int(cache_i16(c, seg + int(arena - 2) * 2))
		offset := int(cache_i32(c, seg + 4 + int(arena - 2) * 4))
		if page_idx < 0 || offset < 0 {
			resource_destroy(&r)
			return {}, "missing resource page"
		}
		page, perr := read_page(c, layout, page_idx, context.temp_allocator)
		if perr != "" {
			resource_destroy(&r)
			return {}, perr
		}
		if offset >= len(page) {
			resource_destroy(&r)
			return {}, "segment starts outside resource page"
		}
		r.arenas[arena] = ArenaSpan{len(r.data), len(page) - offset}
		append(&r.data, ..page[offset:])
	}

	return r, ""
}
