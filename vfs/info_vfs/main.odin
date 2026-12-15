package info_vfs

import "core:fmt"
import "core:mem"
import "core:os"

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

	vfs_state: Info_VFS
	root := init(&vfs_state)
	defer destroy(&vfs_state)

	info := os.vfs_query(root)
	fmt.printf("VFS %q capabilities: %v\n\n", info.name, info.capabilities)

	for path in ([]string{"os", "cpu", "mem", "self"}) {
		abs, aerr := os.get_absolute_path(path, context.allocator, vfs = root)
		if aerr != nil {
			fmt.eprintf("abspath %q: %v\n", path, aerr)
			continue
		}
		defer delete(abs)

		data, rerr := os.read_entire_file(path, context.allocator, vfs = root)
		if rerr != nil {
			fmt.eprintf("read %s: %v\n", abs, rerr)
			continue
		}
		defer delete(data)

		fmt.printf("[%s]\n%s\n", abs, string(data))
	}

	entries, derr := os.read_all_directory_by_path("procs", context.allocator, vfs = root)
	if derr != nil {
		fmt.eprintf("read /procs: %v\n", derr)
		return
	}
	defer os.file_info_slice_delete(entries, context.allocator)

	fmt.printf("[/procs] %d processes\n", len(entries))
	shown := min(len(entries), 5)
	for entry in entries[:shown] {
		fmt.printf("  %s\n", entry.fullpath)
	}
}
