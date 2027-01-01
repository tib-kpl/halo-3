#+feature dynamic-literals
// port/tools/map_icons/main.odin:
// HD map icon tool:
//   - `map_icons encode <src_dir> <dst_dir>`
//   - `map_icons pack --archive-dir D --logo P --out-dir D [...]`
//   - `map_icons install --source S [--dest D] [...]`
package main

import libc "core:c"
import "core:crypto/hash"
import "core:encoding/json"
import "core:fmt"
import "core:image/png"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"

foreign import dl "system:dl"
@(default_calling_convention = "c")
foreign dl {
	dlopen :: proc(filename: cstring, flags: libc.int) -> rawptr ---
	dlsym  :: proc(handle: rawptr, symbol: cstring) -> rawptr ---
}

WebpApi :: struct {
	encode_rgb:           proc "c" (rgb: [^]u8, w, h, stride: libc.int, q: f32, output: ^[^]u8) -> libc.size_t,
	encode_lossless_rgba: proc "c" (rgba: [^]u8, w, h, stride: libc.int, output: ^[^]u8) -> libc.size_t,
	decode_rgb:           proc "c" (data: [^]u8, sz: libc.size_t, w, h: ^libc.int) -> [^]u8,
	decode_rgba:          proc "c" (data: [^]u8, sz: libc.size_t, w, h: ^libc.int) -> [^]u8,
	free:                 proc "c" (ptr: rawptr),
}

load_webp :: proc() -> (WebpApi, bool) {
	h: rawptr
	for lib in ([4]cstring{"libwebp.so.7", "libwebp.so.6", "libwebp.so", "/usr/lib/x86_64-linux-gnu/libwebp.so.6"}) {
		h = dlopen(lib, 1)
		if h != nil do break
	}
	if h == nil do return {}, false
	api := WebpApi{
		encode_rgb = auto_cast dlsym(h, "WebPEncodeRGB"),
		encode_lossless_rgba = auto_cast dlsym(h, "WebPEncodeLosslessRGBA"),
		decode_rgb = auto_cast dlsym(h, "WebPDecodeRGB"),
		decode_rgba = auto_cast dlsym(h, "WebPDecodeRGBA"),
		free = auto_cast dlsym(h, "WebPFree"),
	}
	return api, (api.encode_rgb != nil && api.decode_rgb != nil && api.free != nil)
}

pjoin :: proc(parts: []string, allocator := context.temp_allocator) -> string {
	s, _ := filepath.join(parts, allocator)
	return s
}

img_pixels :: proc(p: $T) -> []u8 {
	when T == [dynamic]u8 {
		return p[:]
	} else {
		return p.buf[:]
	}
}

sha256_hex :: proc(data: []u8, allocator := context.temp_allocator) -> string {
	dig := hash.hash_bytes(.SHA256, data, context.temp_allocator)
	sb := strings.builder_make(allocator)
	for b in dig do fmt.sbprintf(&sb, "%02x", b)
	return strings.to_string(sb)
}

sha256_file :: proc(path: string, allocator := context.temp_allocator) -> (string, bool) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return "", false
	return sha256_hex(data, allocator), true
}

encode_webp_rgb :: proc(api: ^WebpApi, path: string, w, h: int, rgb: []u8, quality: f32) -> bool {
	out_ptr: [^]u8
	sz := api.encode_rgb(raw_data(rgb), libc.int(w), libc.int(h), libc.int(w * 3), quality, &out_ptr)
	if sz == 0 || out_ptr == nil do return false
	defer api.free(out_ptr)
	return os.write_entire_file(path, out_ptr[:int(sz)]) == nil
}

encode_webp_lossless_rgba :: proc(api: ^WebpApi, path: string, w, h: int, rgba: []u8) -> bool {
	out_ptr: [^]u8
	sz := api.encode_lossless_rgba(raw_data(rgba), libc.int(w), libc.int(h), libc.int(w * 4), &out_ptr)
	if sz == 0 || out_ptr == nil do return false
	defer api.free(out_ptr)
	return os.write_entire_file(path, out_ptr[:int(sz)]) == nil
}

decode_webp :: proc(api: ^WebpApi, path: string, rgba: bool, allocator := context.allocator) -> ([]u8, int, int, bool) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil || len(data) == 0 do return nil, 0, 0, false
	w, h: libc.int
	ptr := api.decode_rgba(raw_data(data), libc.size_t(len(data)), &w, &h) if rgba else api.decode_rgb(raw_data(data), libc.size_t(len(data)), &w, &h)
	if ptr == nil || w <= 0 || h <= 0 do return nil, 0, 0, false
	defer api.free(ptr)
	ch := 4 if rgba else 3
	out := make([]u8, int(w) * int(h) * ch, allocator)
	copy(out, ptr[:len(out)])
	return out, int(w), int(h), true
}

// Decode JPEG via libgdk_pixbuf-2.0.so.0 (present in both host and build container),
// falling back to djpeg/ffmpeg if unavailable.
decode_jpeg_pixbuf :: proc(path: string, allocator := context.allocator) -> ([]u8, int, int, bool) {
	h := dlopen("libgdk_pixbuf-2.0.so.0", 1)
	if h == nil { h = dlopen("/usr/lib/x86_64-linux-gnu/libgdk_pixbuf-2.0.so.0", 1) }
	if h == nil do return nil, 0, 0, false
	new_from_file := (proc "c" (filename: cstring, err: ^rawptr) -> rawptr)(dlsym(h, "gdk_pixbuf_new_from_file"))
	get_w := (proc "c" (pb: rawptr) -> libc.int)(dlsym(h, "gdk_pixbuf_get_width"))
	get_h := (proc "c" (pb: rawptr) -> libc.int)(dlsym(h, "gdk_pixbuf_get_height"))
	get_ch := (proc "c" (pb: rawptr) -> libc.int)(dlsym(h, "gdk_pixbuf_get_n_channels"))
	get_stride := (proc "c" (pb: rawptr) -> libc.int)(dlsym(h, "gdk_pixbuf_get_rowstride"))
	get_pixels := (proc "c" (pb: rawptr) -> [^]u8)(dlsym(h, "gdk_pixbuf_get_pixels"))
	unref := (proc "c" (obj: rawptr))(dlsym(h, "g_object_unref"))
	if new_from_file == nil || get_w == nil || get_h == nil || get_ch == nil || get_stride == nil || get_pixels == nil {
		return nil, 0, 0, false
	}
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	gerr: rawptr
	pb := new_from_file(cpath, &gerr)
	if pb == nil do return nil, 0, 0, false
	defer if unref != nil { unref(pb) }
	w := int(get_w(pb))
	h_px := int(get_h(pb))
	ch := int(get_ch(pb))
	stride := int(get_stride(pb))
	px := get_pixels(pb)
	if w <= 0 || h_px <= 0 || px == nil || (ch != 3 && ch != 4) do return nil, 0, 0, false
	out := make([]u8, w * h_px * 3, allocator)
	for y in 0 ..< h_px {
		row := px[y * stride:]
		for x in 0 ..< w {
			di := (y * w + x) * 3
			si := x * ch
			out[di + 0] = row[si + 0]
			out[di + 1] = row[si + 1]
			out[di + 2] = row[si + 2]
		}
	}
	return out, w, h_px, true
}

// Decode PNG, WebP, or JPEG into RGB24
load_image_rgb :: proc(api: ^WebpApi, path: string, allocator := context.allocator) -> ([]u8, int, int, bool) {
	low := strings.to_lower(path, context.temp_allocator)
	if strings.has_suffix(low, ".webp") {
		return decode_webp(api, path, false, allocator)
	}
	if strings.has_suffix(low, ".png") {
		img, err := png.load_from_file(path, {.alpha_drop_if_present}, context.allocator)
		if err != nil do return nil, 0, 0, false
		defer png.destroy(img)
		out := make([]u8, img.width * img.height * 3, allocator)
		copy(out, img_pixels(img.pixels))
		return out, img.width, img.height, true
	}
	if rgb, w, h, ok := decode_jpeg_pixbuf(path, allocator); ok {
		return rgb, w, h, true
	}
	// JPEG fallback: decode to PPM via djpeg or ffmpeg
	tmp_ppm := fmt.tprintf("/tmp/h3_mi_dec_%d.ppm", posix.getpid())
	defer _ = os.remove(tmp_ppm)
	st, _, _, err := os.process_exec({command = {"djpeg", "-pnm", "-outfile", tmp_ppm, path}}, context.temp_allocator)
	if err != nil || st.exit_code != 0 {
		st2, _, _, err2 := os.process_exec({command = {"ffmpeg", "-y", "-loglevel", "error", "-i", path, tmp_ppm}}, context.temp_allocator)
		if err2 != nil || st2.exit_code != 0 do return nil, 0, 0, false
	}
	ppm, perr := os.read_entire_file(tmp_ppm, context.temp_allocator)
	if perr != nil || len(ppm) < 12 do return nil, 0, 0, false
	pos := 0
	next_tok :: proc(d: []u8, p: ^int) -> (string, bool) {
		for p^ < len(d) && (d[p^] == ' ' || d[p^] == '\t' || d[p^] == '\r' || d[p^] == '\n') do p^ += 1
		if p^ < len(d) && d[p^] == '#' {
			for p^ < len(d) && d[p^] != '\n' do p^ += 1
			for p^ < len(d) && (d[p^] == ' ' || d[p^] == '\t' || d[p^] == '\r' || d[p^] == '\n') do p^ += 1
		}
		if p^ >= len(d) do return "", false
		s := p^
		for p^ < len(d) && d[p^] != ' ' && d[p^] != '\t' && d[p^] != '\r' && d[p^] != '\n' do p^ += 1
		return string(d[s:p^]), true
	}
	m, _ := next_tok(ppm, &pos)
	ws, _ := next_tok(ppm, &pos)
	hs, _ := next_tok(ppm, &pos)
	_, _ = next_tok(ppm, &pos)
	w, ow := strconv.parse_int(ws, 10)
	h, oh := strconv.parse_int(hs, 10)
	if m != "P6" || !ow || !oh || pos + 1 + w*h*3 > len(ppm) do return nil, 0, 0, false
	out := make([]u8, w * h * 3, allocator)
	copy(out, ppm[pos + 1 : pos + 1 + w*h*3])
	return out, w, h, true
}

lanczos3 :: proc(x: f64) -> f64 {
	ax := math.abs(x)
	if ax < 1e-9 do return 1.0
	if ax >= 3.0 do return 0.0
	px := math.PI * ax
	return (math.sin(px) / px) * (math.sin(px / 3.0) / (px / 3.0))
}

resize_img :: proc(src: []u8, sw, sh, dw, dh, ch: int, allocator := context.allocator) -> []u8 {
	tmp := make([]f64, dw * sh * ch, context.temp_allocator)
	sx_scale := f64(sw) / f64(dw)
	sup_x := 3.0 * max(1.0, sx_scale)
	for y in 0 ..< sh {
		for dx in 0 ..< dw {
			center := (f64(dx) + 0.5) * sx_scale - 0.5
			x0 := max(0, int(math.floor(center - sup_x)))
			x1 := min(sw - 1, int(math.ceil(center + sup_x)))
			acc: [4]f64
			wsum := 0.0
			for sx := x0; sx <= x1; sx += 1 {
				w := lanczos3((f64(sx) - center) / max(1.0, sx_scale))
				off := (y * sw + sx) * ch
				for c in 0 ..< ch do acc[c] += f64(src[off + c]) * w
				wsum += w
			}
			doff := (y * dw + dx) * ch
			if wsum != 0 { for c in 0 ..< ch do tmp[doff + c] = acc[c] / wsum }
		}
	}
	out := make([]u8, dw * dh * ch, allocator)
	sy_scale := f64(sh) / f64(dh)
	sup_y := 3.0 * max(1.0, sy_scale)
	for dy in 0 ..< dh {
		center := (f64(dy) + 0.5) * sy_scale - 0.5
		y0 := max(0, int(math.floor(center - sup_y)))
		y1 := min(sh - 1, int(math.ceil(center + sup_y)))
		for dx in 0 ..< dw {
			acc: [4]f64
			wsum := 0.0
			for sy := y0; sy <= y1; sy += 1 {
				w := lanczos3((f64(sy) - center) / max(1.0, sy_scale))
				off := (sy * dw + dx) * ch
				for c in 0 ..< ch do acc[c] += tmp[off + c] * w
				wsum += w
			}
			doff := (dy * dw + dx) * ch
			if wsum != 0 {
				for c in 0 ..< ch do out[doff + c] = u8(clamp(math.round(acc[c] / wsum), 0.0, 255.0))
			}
		}
	}
	return out
}

// ---- Subcommand 1: encode ----

cmd_encode :: proc(api: ^WebpApi, src_dir, dst_dir: string) -> int {
	if !os.exists(src_dir) do return 0
	entries, err := os.read_all_directory_by_path(src_dir, context.temp_allocator)
	if err != nil do return 0

	names := make([dynamic]string, 0, len(entries), context.temp_allocator)
	for e in entries {
		low := strings.to_lower(e.name, context.temp_allocator)
		if strings.has_suffix(low, ".jpg") || strings.has_suffix(low, ".jpeg") || strings.has_suffix(low, ".png") || strings.has_suffix(low, ".webp") {
			append(&names, e.name)
		}
	}
	if len(names) == 0 do return 0
	slice.sort(names[:])
	_ = os.make_directory_all(dst_dir)

	manifest := strings.builder_make(context.temp_allocator)
	count := 0
	total_bytes: i64 = 0
	for nm in names {
		p := pjoin({src_dir, nm})
		dot := strings.last_index_byte(nm, '.')
		if dot <= 0 do continue
		stem := nm[:dot]
		if len(stem) >= 115 do continue
		valid := true
		for ch in stem {
			if !((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '-') {
				valid = false; break
			}
		}
		if !valid do continue

		out_p := pjoin({dst_dir, fmt.tprintf("%s.webp", stem)})
		low := strings.to_lower(nm, context.temp_allocator)
		if strings.has_suffix(low, ".webp") {
			b, rerr := os.read_entire_file(p, context.temp_allocator)
			if rerr != nil do continue
			_ = os.write_entire_file(out_p, b)
		} else {
			rgb, w, h, ok := load_image_rgb(api, p, context.temp_allocator)
			if !ok { fmt.eprintfln("map_icons: failed to decode %s", p); return 1 }
			if !encode_webp_rgb(api, out_p, w, h, rgb, 85.0) {
				fmt.eprintfln("map_icons: failed to encode %s", out_p); return 1
			}
		}
		dig, ok_d := sha256_file(out_p)
		if !ok_d do return 1
		fi, _ := os.stat(out_p, context.temp_allocator)
		total_bytes += fi.size
		fmt.sbprintfln(&manifest, "%s.webp %s", stem, dig)
		count += 1
	}
	if count == 0 do return 0
	m_str := strings.to_string(manifest)
	bundle_sha := sha256_hex(transmute([]u8)m_str)
	_ = os.write_entire_file(pjoin({dst_dir, "hd_map_icons.sha256"}), transmute([]u8)fmt.tprintf("%s\n", bundle_sha))
	fmt.printfln("    [ok] encoded %d HD map icons as WebP (%.2f MiB, sha256=%s)", count, f64(total_bytes) / (1024.0 * 1024.0), bundle_sha[:12])
	return 0
}

// ---- Subcommand 2: pack ----

cmd_pack :: proc(api: ^WebpApi, args: []string) -> int {
	archive_dir, logo_path, out_dir, poses_json, tarball := "", "", "", "", ""
	quality := 92
	native := false
	width, height := 1392, 456

	for i := 0; i < len(args); i += 1 {
		a := args[i]
		if a == "--native" { native = true; continue }
		if a == "--archive-dir" && i + 1 < len(args) { i += 1; archive_dir = args[i]; continue }
		if a == "--logo" && i + 1 < len(args) { i += 1; logo_path = args[i]; continue }
		if a == "--out-dir" && i + 1 < len(args) { i += 1; out_dir = args[i]; continue }
		if a == "--poses" && i + 1 < len(args) { i += 1; poses_json = args[i]; continue }
		if a == "--tarball" && i + 1 < len(args) { i += 1; tarball = args[i]; continue }
		if a == "--quality" && i + 1 < len(args) { i += 1; quality, _ = strconv.parse_int(args[i], 10); continue }
		if a == "--width" && i + 1 < len(args) { i += 1; width, _ = strconv.parse_int(args[i], 10); continue }
		if a == "--height" && i + 1 < len(args) { i += 1; height, _ = strconv.parse_int(args[i], 10); continue }
		if a == "--match-blf-dir" && i + 1 < len(args) { i += 1; continue }
	}
	if archive_dir == "" || logo_path == "" || out_dir == "" {
		fmt.eprintln("usage: map_icons pack --archive-dir D --logo P --out-dir D [--poses J] [--quality 92] [--native] [--width W] [--height H] [--tarball T]")
		return 2
	}
	icons_dir := pjoin({out_dir, "icons"})
	_ = os.make_directory_all(icons_dir)

	blfs := make([dynamic]string)
	if poses_json != "" && os.exists(poses_json) {
		raw, _ := os.read_entire_file(poses_json, context.temp_allocator)
		if val, jerr := json.parse(raw, .JSON, allocator = context.temp_allocator); jerr == .None {
			if obj, ok := val.(json.Object); ok {
				for k in obj do append(&blfs, strings.clone(k))
			}
		}
	} else if entries, err := os.read_all_directory_by_path(archive_dir, context.temp_allocator); err == nil {
		for e in entries {
			if os.exists(pjoin({archive_dir, e.name, fmt.tprintf("%s_crop_hires.png", e.name)})) {
				append(&blfs, strings.clone(e.name))
			}
		}
	}
	slice.sort(blfs[:])

	manifest_icons := make(json.Object)
	total_bytes: i64 = 0
	for blf in blfs {
		src := pjoin({archive_dir, blf, fmt.tprintf("%s_crop_hires.png", blf)})
		if !os.exists(src) do continue
		rgb, w, h, ok := load_image_rgb(api, src, context.temp_allocator)
		if !ok do continue
		if !native && (w != width || h != height) {
			rgb = resize_img(rgb, w, h, width, height, 3, context.temp_allocator)
			w, h = width, height
		}
		dst := pjoin({icons_dir, fmt.tprintf("%s.webp", blf)})
		if !encode_webp_rgb(api, dst, w, h, rgb, f32(quality)) { fmt.eprintfln("failed encoding %s", dst); return 1 }
		fi, _ := os.stat(dst, context.temp_allocator)
		dig, _ := sha256_file(dst, context.allocator)
		total_bytes += fi.size
		manifest_icons[blf] = json.Object{
			"path"   = fmt.aprintf("icons/%s.webp", blf),
			"width"  = i64(w),
			"height" = i64(h),
			"bytes"  = fi.size,
			"gamma"  = 1.0,
			"sha256" = dig,
		}
	}

	logo_img, lerr := png.load_from_file(logo_path, {.alpha_add_if_missing}, context.allocator)
	if lerr != nil { fmt.eprintfln("cannot load logo %s: %v", logo_path, lerr); return 1 }
	defer png.destroy(logo_img)
	logo_dst := pjoin({out_dir, "bungie_hd_logo.webp"})
	if !encode_webp_lossless_rgba(api, logo_dst, logo_img.width, logo_img.height, img_pixels(logo_img.pixels)) { return 1 }
	lfi, _ := os.stat(logo_dst, context.temp_allocator)
	ldig, _ := sha256_file(logo_dst, context.allocator)
	total_bytes += lfi.size

	manifest := json.Object{
		"format"      = "webp",
		"quality"     = i64(quality),
		"native_crop" = native,
		"watermark"   = json.Object{
			"path"        = "bungie_hd_logo.webp",
			"width"       = i64(logo_img.width),
			"height"      = i64(logo_img.height),
			"bytes"       = lfi.size,
			"sha256"      = ldig,
			"x_ratio"     = 386.0 / 463.0,
			"y_ratio"     = 123.0 / 152.0,
			"w_ratio"     = 65.0 / 463.0,
			"h_ratio"     = 25.0 / 152.0,
			"alpha_scale" = 1.25,
		},
		"count"       = i64(len(manifest_icons)),
		"total_bytes" = total_bytes,
		"icons"       = manifest_icons,
	}
	mb, _ := json.marshal(manifest, {pretty = true, use_spaces = true, spaces = 2})
	_ = os.write_entire_file(pjoin({out_dir, "manifest.json"}), mb)

	if tarball != "" {
		_ = os.make_directory_all(filepath.dir(tarball))
		st, _, stderr, _ := os.process_exec({command = {"tar", "-czf", tarball, "-C", out_dir, "manifest.json", "bungie_hd_logo.webp", "icons"}}, context.temp_allocator)
		if st.exit_code != 0 { fmt.eprintln("tar failed:", string(stderr)); return 1 }
	}
	fmt.printfln("[pack] Packaged %d clean WebP icons + logo (%.2f MiB total) -> %s", len(manifest_icons), f64(total_bytes) / (1024.0 * 1024.0), out_dir)
	return 0
}

// ---- Subcommand 3: install ----

cmd_install :: proc(api: ^WebpApi, args: []string) -> int {
	source := ""
	dest := "play/userdata/hd_map_icons"
	watermark := true
	jpeg_q := 95
	verify := true

	for i := 0; i < len(args); i += 1 {
		a := args[i]
		if a == "--no-watermark" { watermark = false; continue }
		if a == "--skip-verify" { verify = false; continue }
		if a == "--source" && i + 1 < len(args) { i += 1; source = args[i]; continue }
		if a == "--dest" && i + 1 < len(args) { i += 1; dest = args[i]; continue }
		if a == "--jpeg-quality" && i + 1 < len(args) { i += 1; jpeg_q, _ = strconv.parse_int(args[i], 10); continue }
	}
	if source == "" {
		fmt.eprintln("usage: map_icons install --source URL_OR_PATH [--dest D] [--no-watermark] [--jpeg-quality 95] [--skip-verify]")
		return 2
	}
	_ = os.make_directory_all(dest)

	tmp := fmt.tprintf("/tmp/h3_map_icons_%d_%d", posix.getpid(), time.now()._nsec % 100000)
	_ = os.make_directory_all(tmp)
	defer _ = os.remove_all(tmp)

	src_dir := source
	if strings.has_prefix(source, "http://") || strings.has_prefix(source, "https://") {
		arc := pjoin({tmp, "release.tar.gz"})
		fmt.printfln("[install] Downloading %s ...", source)
		st, _, stderr, _ := os.process_exec({command = {"curl", "-fsSL", "-o", arc, source}}, context.temp_allocator)
		if st.exit_code != 0 { fmt.eprintln("download failed:", string(stderr)); return 1 }
		src_dir = pjoin({tmp, "unpacked"})
		_ = os.make_directory_all(src_dir)
		st2, _, stderr2, _ := os.process_exec({command = {"tar", "-xzf", arc, "-C", src_dir}}, context.temp_allocator)
		if st2.exit_code != 0 { fmt.eprintln("extract failed:", string(stderr2)); return 1 }
	} else if strings.has_suffix(source, ".tar.gz") || strings.has_suffix(source, ".tgz") {
		src_dir = pjoin({tmp, "unpacked"})
		_ = os.make_directory_all(src_dir)
		st, _, stderr, _ := os.process_exec({command = {"tar", "-xzf", source, "-C", src_dir}}, context.temp_allocator)
		if st.exit_code != 0 { fmt.eprintln("extract failed:", string(stderr)); return 1 }
	}

	m_bytes, merr := os.read_entire_file(pjoin({src_dir, "manifest.json"}), context.allocator)
	if merr != nil { fmt.eprintfln("Missing manifest.json in %s", src_dir); return 1 }
	m_val, jerr := json.parse(m_bytes, .JSON, parse_integers = true)
	if jerr != .None { fmt.eprintln("invalid manifest.json"); return 1 }
	m_obj, _ := m_val.(json.Object)

	j_str :: proc(o: json.Object, k: string, def := "") -> string {
		if v, ok := o[k]; ok { if s, oks := v.(json.String); oks do return s }
		return def
	}
	j_f64 :: proc(o: json.Object, k: string, def: f64) -> f64 {
		if v, ok := o[k]; ok {
			#partial switch n in v {
			case json.Float:   return n
			case json.Integer: return f64(n)
			}
		}
		return def
	}

	wm_obj, _ := m_obj["watermark"].(json.Object)
	logo_rgba: []u8
	logo_w, logo_h := 0, 0
	if watermark {
		lp := pjoin({src_dir, j_str(wm_obj, "path", "bungie_hd_logo.webp")})
		if verify {
			want := j_str(wm_obj, "sha256")
			got, ok := sha256_file(lp)
			if want != "" && (!ok || got != want) { fmt.eprintfln("SHA-256 mismatch for %s", lp); return 1 }
		}
		ok_l: bool
		logo_rgba, logo_w, logo_h, ok_l = decode_webp(api, lp, true)
		if !ok_l { fmt.eprintfln("failed to decode logo %s", lp); return 1 }
	}

	icons_obj, _ := m_obj["icons"].(json.Object)
	keys := make([dynamic]string, 0, len(icons_obj), context.temp_allocator)
	for k in icons_obj do append(&keys, k)
	slice.sort(keys[:])

	total_bytes: i64 = 0
	for blf in keys {
		meta, _ := icons_obj[blf].(json.Object)
		wp := pjoin({src_dir, j_str(meta, "path")})
		if verify {
			want := j_str(meta, "sha256")
			got, ok := sha256_file(wp)
			if want != "" && (!ok || got != want) { fmt.eprintfln("SHA-256 mismatch for %s", blf); return 1 }
		}
		rgb, w, h, ok := decode_webp(api, wp, false, context.temp_allocator)
		if !ok { fmt.eprintfln("failed decoding %s", wp); return 1 }

		if watermark && len(logo_rgba) > 0 {
			lw := int(math.round(f64(w) * j_f64(wm_obj, "w_ratio", 65.0 / 463.0)))
			lh := int(math.round(f64(h) * j_f64(wm_obj, "h_ratio", 25.0 / 152.0)))
			lx := int(math.round(f64(w) * j_f64(wm_obj, "x_ratio", 386.0 / 463.0)))
			ly := int(math.round(f64(h) * j_f64(wm_obj, "y_ratio", 123.0 / 152.0)))
			ascale := j_f64(wm_obj, "alpha_scale", 1.25)
			lrs := resize_img(logo_rgba, logo_w, logo_h, lw, lh, 4, context.temp_allocator)
			for dy in 0 ..< lh {
				py := ly + dy
				if py < 0 || py >= h do continue
				for dx in 0 ..< lw {
					px := lx + dx
					if px < 0 || px >= w do continue
					a := clamp(f64(lrs[(dy * lw + dx) * 4 + 3]) * ascale / 255.0, 0.0, 1.0)
					off := (py * w + px) * 3
					for c in 0 ..< 3 {
						rgb[off + c] = u8(clamp(math.round(f64(rgb[off + c]) * (1.0 - a) + 255.0 * a), 0.0, 255.0))
					}
				}
			}
		}

		out_p := pjoin({dest, fmt.tprintf("%s.jpg", blf)})
		if !write_jpeg_rgb(out_p, w, h, rgb, jpeg_q) { fmt.eprintfln("failed writing %s", out_p); return 1 }
		fi, _ := os.stat(out_p, context.temp_allocator)
		total_bytes += fi.size
	}
	fmt.printfln("[install] Installed %d HD map icons (JPEG q=%d 4:4:4, %.2f MiB total) -> %s",
		len(keys), jpeg_q, f64(total_bytes) / (1024.0 * 1024.0), dest)
	return 0
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: map_icons <encode SRC DST | pack ... | install ...>")
		os.exit(2)
	}
	api, ok := load_webp()
	if !ok {
		fmt.eprintln("map_icons: libwebp shared library not found (libwebp.so.7 / libwebp.so.6)")
		os.exit(1)
	}
	switch os.args[1] {
	case "encode":
		if len(os.args) < 4 { fmt.eprintln("usage: map_icons encode SRC_DIR DST_DIR"); os.exit(2) }
		os.exit(cmd_encode(&api, os.args[2], os.args[3]))
	case "pack":
		os.exit(cmd_pack(&api, os.args[2:]))
	case "install":
		os.exit(cmd_install(&api, os.args[2:]))
	case:
		fmt.eprintfln("unknown subcommand: %s", os.args[1])
		os.exit(2)
	}
}
