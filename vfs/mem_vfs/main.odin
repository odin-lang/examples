package mem_vfs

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

	mem_state: Mem_VFS
	root, ierr := init(&mem_state)
	if ierr != nil {
		fmt.eprintf("init failed: %v\n", ierr)
		return
	}
	defer destroy(&mem_state)

	info := os.vfs_query(root)
	fmt.printf("VFS %q capabilities: %v\n\n", info.name, info.capabilities)

	if err := os.mkdir_all("notes/2026", vfs = root); err != nil {
		fmt.eprintf("mkdir_all failed: %v\n", err)
		return
	}
	if err := os.write_entire_file("notes/2026/hello.txt", transmute([]byte)string("hello from mem_vfs"), vfs = root); err != nil {
		fmt.eprintf("write failed: %v\n", err)
		return
	}
	if err := os.write_entire_file("notes/scratch.bin", []byte{1, 2, 3, 4, 5, 6}, vfs = root); err != nil {
		fmt.eprintf("write failed: %v\n", err)
		return
	}

	if f, err := os.open("notes/scratch.bin", {.Read, .Write}, vfs = root); err == nil {
		defer os.close(f)
		_ = os.zero_range(f, 2, 2)
		_ = os.truncate(f, 5)
	}

	_ = os.rename("notes/2026/hello.txt", "notes/2026/greeting.txt", root, root)

	w := os.walker_create("", vfs = root)
	defer os.walker_destroy(&w)
	fmt.println("Tree:")
	for fi in os.walker_walk(&w) {
		fmt.printf("  %-10v %4d  %s\n", fi.type, fi.size, fi.fullpath)
	}

	if data, err := os.read_entire_file("notes/2026/greeting.txt", context.allocator, vfs = root); err == nil {
		defer delete(data)
		fmt.printf("\n/notes/2026/greeting.txt: %q\n", string(data))
	}
	if data, err := os.read_entire_file("notes/scratch.bin", context.allocator, vfs = root); err == nil {
		defer delete(data)
		fmt.printf("/notes/scratch.bin:       %v\n", data)
	}

	_ = os.remove_all("notes", vfs = root)
	fmt.printf("\nAfter remove_all(\"notes\"), exists = %v\n", os.exists("notes", vfs = root))
}
