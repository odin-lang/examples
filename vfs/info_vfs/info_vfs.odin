package info_vfs

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/info"

Info_VFS :: struct {
	allocator:   runtime.Allocator,
	root_handle: _Info_Handle,
	root_file:   os.VFS_File,
}

@(private="file")
_Info_Kind :: enum u8 {
	Root_Dir,
	Procs_Dir,
	CPU_File,
	OS_File,
	Mem_File,
	Self_File,
	Proc_File,
}

@(private="file")
_Info_Handle :: struct {
	kind: _Info_Kind,
	pid:  int,
	path: string,
	data: []u8,
}

@(private="file")
_Info_Dir_Iter :: struct {
	entries: [dynamic]string,
	index:   int,
}

init :: proc(v: ^Info_VFS, allocator := context.allocator) -> ^os.File {
	v^ = {
		allocator   = allocator,
		root_handle = {kind = .Root_Dir, path = ""},
	}
	return os.vfs_root_init(&v.root_file, &_info_vfs_vtable, v, &v.root_handle)
}

destroy :: proc(v: ^Info_VFS) {
	v^ = {}
}

@(private="file")
_info_classify :: proc(norm: string) -> (kind: _Info_Kind, pid: int, ok: bool) {
	switch norm {
	case "":      return .Root_Dir, 0, true
	case "procs": return .Procs_Dir, 0, true
	case "cpu":   return .CPU_File, 0, true
	case "os":    return .OS_File, 0, true
	case "mem":   return .Mem_File, 0, true
	case "self":  return .Self_File, os.get_pid(), true
	}
	if strings.has_prefix(norm, "procs/") {
		rest := norm[len("procs/"):]
		if parsed, parsed_ok := strconv.parse_int(rest); parsed_ok && parsed >= 0 {
			return .Proc_File, parsed, true
		}
	}
	return {}, 0, false
}

@(private="file")
_info_is_dir :: proc(kind: _Info_Kind) -> bool {
	return kind == .Root_Dir || kind == .Procs_Dir
}

@(private="file")
_info_render :: proc(kind: _Info_Kind, pid: int, allocator: runtime.Allocator) -> (data: []u8, err: os.Error) {
	sb := strings.builder_make(allocator) or_return
	defer if err != nil {
		strings.builder_destroy(&sb)
	}

	switch kind {
	case .CPU_File:
		fmt.sbprintf(&sb, "name: %s\n", info.cpu_name())
		if phys, logi, ok := info.cpu_core_count(); ok {
			fmt.sbprintf(&sb, "cores_physical: %d\ncores_logical: %d\n", phys, logi)
		}
		fmt.sbprintf(&sb, "features: %v\n", info.cpu_features())

	case .OS_File:
		ver, ok := info.os_version(allocator)
		defer info.destroy_os_version(ver, allocator)
		if ok {
			fmt.sbprintf(&sb, "platform: %v\nfull: %s\n", ver.platform, ver.full)
			if ver.release != "" {
				fmt.sbprintf(&sb, "release: %s\n", ver.release)
			}
			fmt.sbprintf(&sb, "os_version: %d.%d.%d\n", ver.os.major, ver.os.minor, ver.os.patch)
			fmt.sbprintf(&sb, "kernel_version: %d.%d.%d\n", ver.kernel.major, ver.kernel.minor, ver.kernel.patch)
		} else {
			fmt.sbprintln(&sb, "platform: unknown")
		}

	case .Mem_File:
		if total_ram, free_ram, total_swap, free_swap, ok := info.ram_stats(); ok {
			fmt.sbprintf(&sb, "total_ram: %d\nfree_ram: %d\ntotal_swap: %d\nfree_swap: %d\n", total_ram, free_ram, total_swap, free_swap)
		} else {
			fmt.sbprintln(&sb, "ram: unavailable")
		}

	case .Self_File, .Proc_File:
		want := os.Process_Info_Fields{.PPid, .Executable_Path, .Command_Args, .Working_Dir}
		pi, perr := os.process_info(pid, want, allocator)
		defer os.free_process_info(pi, allocator)
		if perr != nil && pi.fields == {} {
			return nil, perr
		}
		fmt.sbprintf(&sb, "pid: %d\n", pi.pid)
		if .PPid in pi.fields {
			fmt.sbprintf(&sb, "ppid: %d\n", pi.ppid)
		}
		if .Executable_Path in pi.fields {
			fmt.sbprintf(&sb, "executable: %s\n", pi.executable_path)
		}
		if .Working_Dir in pi.fields {
			fmt.sbprintf(&sb, "working_dir: %s\n", pi.working_dir)
		}
		if .Command_Args in pi.fields {
			fmt.sbprint(&sb, "args:")
			for a in pi.command_args {
				fmt.sbprintf(&sb, " %q", a)
			}
			fmt.sbprintln(&sb)
		}

	case .Root_Dir, .Procs_Dir:
		return nil, .Is_Dir
	}

	return sb.buf[:], nil
}

@(private="file")
_info_fill_stat :: proc(norm: string, kind: _Info_Kind, size: i64, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	fullpath: string
	if norm == "" {
		fullpath = strings.clone("/", allocator) or_return
	} else {
		fullpath = strings.concatenate({"/", norm}, allocator) or_return
	}
	idx := strings.last_index_byte(fullpath, '/')
	name := "/" if norm == "" else fullpath[idx + 1:]
	is_dir := _info_is_dir(kind)
	return {
		fullpath = fullpath,
		name     = name,
		size     = 0 if is_dir else size,
		mode     = os.Permissions_Read_All + {.Execute_User, .Execute_Group, .Execute_Other} if is_dir else os.Permissions_Read_All,
		type     = .Directory if is_dir else .Regular,
	}, nil
}

@(private="file")
_info_resolve :: proc(v: ^Info_VFS, dir: rawptr, path: string) -> (norm: string, err: os.Error) {
	dh := (^_Info_Handle)(dir)
	if !_info_is_dir(dh.kind) {
		return "", .Invalid_Dir
	}
	return os.vfs_resolve_subpath(dh.path, path, v.allocator)
}

@(private="file")
_info_query :: proc(data: rawptr) -> os.VFS_Info {
	return {
		name            = "info",
		capabilities    = {.Read, .Random_Read, .Dirs},
		lookback_window = -1,
	}
}

@(private="file")
_info_open :: proc(data: rawptr, dir: rawptr, path: string, flags: os.File_Flags, perm: os.Permissions) -> (h: rawptr, err: os.Error) {
	v := (^Info_VFS)(data)
	if (.Write in flags) || (.Create in flags) || (.Trunc in flags) || (.Append in flags) {
		return nil, .Permission_Denied
	}
	norm := _info_resolve(v, dir, path) or_return
	defer if err != nil {
		delete(norm, v.allocator)
	}
	kind, pid, ok := _info_classify(norm)
	if !ok {
		return nil, .Not_Exist
	}
	rendered: []u8
	if !_info_is_dir(kind) {
		rendered = _info_render(kind, pid, v.allocator) or_return
	}
	defer if err != nil {
		delete(rendered, v.allocator)
	}
	ih := new(_Info_Handle, v.allocator) or_return
	ih^ = {kind = kind, pid = pid, path = norm, data = rendered}
	return ih, nil
}

@(private="file")
_info_close :: proc(data: rawptr, h: rawptr) -> os.Error {
	v := (^Info_VFS)(data)
	ih := (^_Info_Handle)(h)
	delete(ih.path, v.allocator)
	delete(ih.data, v.allocator)
	free(ih, v.allocator)
	return nil
}

@(private="file")
_info_read_at :: proc(data: rawptr, h: rawptr, p: []byte, offset: i64) -> (int, os.Error) {
	ih := (^_Info_Handle)(h)
	if _info_is_dir(ih.kind) {
		return 0, .Is_Dir
	}
	if offset < 0 {
		return 0, .Invalid_Offset
	}
	if offset >= i64(len(ih.data)) {
		return 0, .EOF
	}
	return copy(p, ih.data[offset:]), nil
}

@(private="file")
_info_stat :: proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	v := (^Info_VFS)(data)
	norm := _info_resolve(v, dir, path) or_return
	defer delete(norm, v.allocator)
	kind, pid, ok := _info_classify(norm)
	if !ok {
		return {}, .Not_Exist
	}
	size: i64
	if !_info_is_dir(kind) {
		rendered := _info_render(kind, pid, v.allocator) or_return
		size = i64(len(rendered))
		delete(rendered, v.allocator)
	}
	return _info_fill_stat(norm, kind, size, allocator)
}

@(private="file")
_info_fstat :: proc(data: rawptr, h: rawptr, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	ih := (^_Info_Handle)(h)
	return _info_fill_stat(ih.path, ih.kind, i64(len(ih.data)), allocator)
}

@(private="file")
_info_abspath :: proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (res: string, err: os.Error) {
	v := (^Info_VFS)(data)
	norm := _info_resolve(v, dir, path) or_return
	defer delete(norm, v.allocator)
	if norm == "" {
		return strings.clone("/", allocator)
	}
	return strings.concatenate({"/", norm}, allocator)
}

@(private="file")
_info_dir_open :: proc(data: rawptr, dir: rawptr) -> (dh: rawptr, err: os.Error) {
	v := (^Info_VFS)(data)
	ih := (^_Info_Handle)(dir)
	if !_info_is_dir(ih.kind) {
		return nil, .Invalid_Dir
	}
	it := new(_Info_Dir_Iter, v.allocator) or_return
	it.entries.allocator = v.allocator
	defer if err != nil {
		_ = _info_dir_close(data, it)
	}

	switch ih.kind {
	case .Root_Dir:
		for name in ([]string{"cpu", "mem", "os", "procs", "self"}) {
			append(&it.entries, strings.clone(name, v.allocator) or_return) or_return
		}
	case .Procs_Dir:
		pids := os.process_list(v.allocator) or_return
		defer delete(pids, v.allocator)
		slice.sort(pids)
		reserve(&it.entries, len(pids)) or_return
		buf: [32]u8
		for pid in pids {
			s := fmt.bprintf(buf[:], "procs/%d", pid)
			append(&it.entries, strings.clone(s, v.allocator) or_return) or_return
		}
	case .CPU_File, .OS_File, .Mem_File, .Self_File, .Proc_File:
		return nil, .Invalid_Dir
	}
	return it, nil
}

@(private="file")
_info_dir_next :: proc(data: rawptr, dh: rawptr, allocator: runtime.Allocator) -> (fi: os.File_Info, ok: bool, err: os.Error) {
	it := (^_Info_Dir_Iter)(dh)
	if it.index >= len(it.entries) {
		return {}, false, nil
	}
	norm := it.entries[it.index]
	it.index += 1
	kind, _, _ := _info_classify(norm)
	fi = _info_fill_stat(norm, kind, 0, allocator) or_return
	return fi, true, nil
}

@(private="file")
_info_dir_close :: proc(data: rawptr, dh: rawptr) -> os.Error {
	v := (^Info_VFS)(data)
	it := (^_Info_Dir_Iter)(dh)
	for e in it.entries {
		delete(e, v.allocator)
	}
	delete(it.entries)
	free(it, v.allocator)
	return nil
}

@(private="file", rodata)
_info_vfs_vtable := os.VFS_VTable{
	query     = _info_query,
	open      = _info_open,
	close     = _info_close,
	read_at   = _info_read_at,
	stat      = _info_stat,
	fstat     = _info_fstat,
	abspath   = _info_abspath,
	dir_open  = _info_dir_open,
	dir_next  = _info_dir_next,
	dir_close = _info_dir_close,
}
