package overlay_vfs

import "core:archive/zip"
import "core:bytes"
import "core:fmt"
import "core:mem"
import "core:os"

@(private="file")
_build_zip :: proc(entries: [][2]string, allocator := context.allocator) -> (buf: bytes.Buffer, err: zip.Error) {
	bytes.buffer_init_allocator(&buf, 0, 0, allocator)
	defer if err != nil {
		bytes.buffer_destroy(&buf)
	}
	zw: zip.Writer
	zip.create(&zw, bytes.buffer_to_stream(&buf), allocator = allocator) or_return
	defer zip.close(&zw)
	for e in entries {
		zip.write_entry(&zw, e[0], transmute([]u8)e[1]) or_return
	}
	zip.commit(&zw) or_return
	return buf, nil
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	defer {
		for _, leak in track.allocation_map {
			fmt.eprintf("%v leaked %m\n", leak.location, leak.size)
		}
		for bad in track.bad_free_array {
			fmt.eprintf("%v bad free at %p\n", bad.location, bad.memory)
		}
		mem.tracking_allocator_destroy(&track)
	}

	base_buf, berr := _build_zip({
		{"config.ini",        "theme = default\n"},
		{"textures/hero.txt", "hero: base\n"},
		{"shaders/basic.txt", "shader: base\n"},
	})
	if berr != nil {
		fmt.eprintf("build base zip failed: %v\n", berr)
		return
	}
	defer bytes.buffer_destroy(&base_buf)

	style_buf, serr := _build_zip({
		{"hero.txt", "hero: style_one override\n"},
		{"ui.txt",   "ui: style_one addition\n"},
	})
	if serr != nil {
		fmt.eprintf("build style zip failed: %v\n", serr)
		return
	}
	defer bytes.buffer_destroy(&style_buf)

	base_zr, style_zr: zip.Reader
	if err := zip.open(&base_zr, bytes.buffer_to_bytes(&base_buf)); err != nil {
		fmt.eprintf("open base zip failed: %v\n", err)
		return
	}
	defer zip.close(&base_zr)

	if err := zip.open(&style_zr, bytes.buffer_to_bytes(&style_buf)); err != nil {
		fmt.eprintf("open style zip failed: %v\n", err)
		return
	}
	defer zip.close(&style_zr)

	base_root, brerr := zip.to_file(&base_zr)
	if brerr != nil {
		fmt.eprintf("base zip.to_file failed: %v\n", brerr)
		return
	}
	style_root, srerr := zip.to_file(&style_zr)
	if srerr != nil {
		fmt.eprintf("style zip.to_file failed: %v\n", srerr)
		return
	}

	mods_path, merr := os.make_directory_temp("", "overlay-vfs-mods-*", context.allocator)
	if merr != nil {
		fmt.eprintf("make_directory_temp failed: %v\n", merr)
		return
	}
	defer {
		_ = os.remove_all(mods_path)
		delete(mods_path)
	}

	mods_dir, oerr := os.open(mods_path)
	if oerr != nil {
		fmt.eprintf("open mods dir failed: %v\n", oerr)
		return
	}
	defer os.close(mods_dir)

	if werr := os.write_entire_file("config.ini", transmute([]byte)string("theme = modded\n"), vfs = mods_dir); werr != nil {
		fmt.eprintf("write mods config failed: %v\n", werr)
		return
	}

	overlay: Overlay_VFS
	root := init(&overlay)
	defer destroy(&overlay)

	_ = mount(&overlay, base_root, 1)
	_ = mount(&overlay, style_root, 10, prefix = "textures")
	_ = mount(&overlay, mods_dir, 100)

	info := os.vfs_query(root)
	fmt.printf("VFS %q capabilities: %v\n\n", info.name, info.capabilities)

	w := os.walker_create("", vfs = root)
	defer os.walker_destroy(&w)
	for fi in os.walker_walk(&w) {
		if fi.type != .Regular {
			continue
		}
		rel := fi.fullpath[1:]
		data, rerr := os.read_entire_file(rel, context.allocator, vfs = root)
		if rerr != nil {
			fmt.eprintf("read %s: %v\n", fi.fullpath, rerr)
			continue
		}
		fmt.printf("%-20s -> %s", fi.fullpath, string(data))
		delete(data)
	}
}
