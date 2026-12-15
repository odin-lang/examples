package overlay_vfs

import "base:runtime"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"

Overlay_VFS :: struct {
	allocator:   runtime.Allocator,
	mu:          sync.RW_Mutex,
	mounts:      [dynamic]_Mount,
	root_handle: _Overlay_Handle,
	root_file:   os.VFS_File,
}

@(private="file")
_Mount :: struct {
	root:     ^os.File,
	priority: int,
	prefix:   string,
}

@(private="file")
_Overlay_Handle :: struct {
	is_dir:  bool,
	path:    string,
	backing: ^os.File,
}

@(private="file")
_Overlay_Dir_Iter :: struct {
	entries: [dynamic]os.File_Info,
	index:   int,
}

init :: proc(o: ^Overlay_VFS, allocator := context.allocator) -> ^os.File {
	o^ = {
		allocator   = allocator,
		root_handle = {is_dir = true, path = ""},
	}
	o.mounts.allocator = allocator
	return os.vfs_root_init(&o.root_file, &_overlay_vfs_vtable, o, &o.root_handle)
}

destroy :: proc(o: ^Overlay_VFS) {
	sync.rw_mutex_lock(&o.mu)
	for m in o.mounts {
		delete(m.prefix, o.allocator)
	}
	delete(o.mounts)
	sync.rw_mutex_unlock(&o.mu)
	o^ = {}
}

mount :: proc(o: ^Overlay_VFS, root: ^os.File, priority: int, prefix := "") -> (err: os.Error) {
	if root == nil {
		return .Invalid_File
	}
	cleaned := os.vfs_clean_relative_path(prefix, o.allocator) or_return
	defer if err != nil {
		delete(cleaned, o.allocator)
	}

	sync.rw_mutex_lock(&o.mu)
	defer sync.rw_mutex_unlock(&o.mu)

	insert_at := len(o.mounts)
	for m, i in o.mounts {
		if priority >= m.priority {
			insert_at = i
			break
		}
	}
	inject_at(&o.mounts, insert_at, _Mount{root = root, priority = priority, prefix = cleaned}) or_return
	return nil
}

unmount :: proc(o: ^Overlay_VFS, root: ^os.File, prefix := "") -> bool {
	cleaned, cerr := os.vfs_clean_relative_path(prefix, o.allocator)
	if cerr != nil {
		return false
	}
	defer delete(cleaned, o.allocator)

	sync.rw_mutex_lock(&o.mu)
	defer sync.rw_mutex_unlock(&o.mu)

	for m, i in o.mounts {
		if m.root == root && m.prefix == cleaned {
			delete(m.prefix, o.allocator)
			ordered_remove(&o.mounts, i)
			return true
		}
	}
	return false
}

@(private="file")
_mount_subpath :: proc(m: _Mount, norm: string) -> (sub: string, ok: bool) {
	if m.prefix == "" {
		return norm, true
	}
	if norm == m.prefix {
		return "", true
	}
	if strings.has_prefix(norm, m.prefix) && len(norm) > len(m.prefix) && norm[len(m.prefix)] == '/' {
		return norm[len(m.prefix) + 1:], true
	}
	return "", false
}

@(private="file")
_mount_ancestor_child :: proc(m: _Mount, norm: string) -> (child: string, ok: bool) {
	if m.prefix == "" {
		return "", false
	}
	rest: string
	if norm == "" {
		rest = m.prefix
	} else if strings.has_prefix(m.prefix, norm) && len(m.prefix) > len(norm) && m.prefix[len(norm)] == '/' {
		rest = m.prefix[len(norm) + 1:]
	} else {
		return "", false
	}
	if sep := strings.index_byte(rest, '/'); sep >= 0 {
		return rest[:sep], true
	}
	return rest, true
}

@(private="file")
_overlay_has_virtual_dir :: proc(o: ^Overlay_VFS, norm: string) -> bool {
	if norm == "" {
		return true
	}
	for m in o.mounts {
		if _, ok := _mount_ancestor_child(m, norm); ok {
			return true
		}
	}
	return false
}

@(private="file")
_overlay_rewrite_info :: proc(fi: ^os.File_Info, norm: string, allocator: runtime.Allocator) -> os.Error {
	fullpath: string
	if norm == "" {
		fullpath = strings.clone("/", allocator) or_return
	} else {
		fullpath = strings.concatenate({"/", norm}, allocator) or_return
	}
	delete(fi.fullpath, allocator)
	fi.fullpath = fullpath
	idx := strings.last_index_byte(fullpath, '/')
	fi.name = "/" if norm == "" else fullpath[idx + 1:]
	return nil
}

@(private="file")
_overlay_virtual_dir_info :: proc(norm: string, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	fullpath: string
	if norm == "" {
		fullpath = strings.clone("/", allocator) or_return
	} else {
		fullpath = strings.concatenate({"/", norm}, allocator) or_return
	}
	idx := strings.last_index_byte(fullpath, '/')
	name := "/" if norm == "" else fullpath[idx + 1:]
	return {
		fullpath = fullpath,
		name     = name,
		mode     = os.Permissions_Read_All + {.Execute_User, .Execute_Group, .Execute_Other},
		type     = .Directory,
	}, nil
}

@(private="file")
_overlay_resolve :: proc(o: ^Overlay_VFS, dir: rawptr, path: string) -> (norm: string, err: os.Error) {
	dh := (^_Overlay_Handle)(dir)
	if !dh.is_dir {
		return "", .Invalid_Dir
	}
	return os.vfs_resolve_subpath(dh.path, path, o.allocator)
}

@(private="file")
_overlay_query :: proc(data: rawptr) -> os.VFS_Info {
	o := (^Overlay_VFS)(data)
	sync.rw_mutex_shared_lock(&o.mu)
	defer sync.rw_mutex_shared_unlock(&o.mu)

	caps := os.VFS_Capabilities{.Read, .Dirs}
	if len(o.mounts) > 0 {
		all_random := true
		for m in o.mounts {
			if .Random_Read not_in os.vfs_query(m.root).capabilities {
				all_random = false
				break
			}
		}
		if all_random {
			caps += {.Random_Read}
		}
	}
	return {
		name            = "overlay",
		capabilities    = caps,
		lookback_window = -1 if .Random_Read in caps else 0,
	}
}

@(private="file")
_overlay_open :: proc(data: rawptr, dir: rawptr, path: string, flags: os.File_Flags, perm: os.Permissions) -> (h: rawptr, err: os.Error) {
	o := (^Overlay_VFS)(data)
	if (.Write in flags) || (.Create in flags) || (.Trunc in flags) || (.Append in flags) {
		return nil, .Permission_Denied
	}

	sync.rw_mutex_shared_lock(&o.mu)
	defer sync.rw_mutex_shared_unlock(&o.mu)

	norm := _overlay_resolve(o, dir, path) or_return
	defer if err != nil {
		delete(norm, o.allocator)
	}

	for m in o.mounts {
		sub, ok := _mount_subpath(m, norm)
		if !ok {
			continue
		}
		fi, serr := os.stat(sub, o.allocator, vfs = m.root)
		if serr == .Not_Exist {
			continue
		}
		if serr != nil {
			return nil, serr
		}
		is_dir := fi.type == .Directory
		os.file_info_delete(fi, o.allocator)

		if is_dir {
			oh := new(_Overlay_Handle, o.allocator) or_return
			oh^ = {is_dir = true, path = norm}
			return oh, nil
		}
		backing := os.open(sub, {.Read}, vfs = m.root) or_return
		defer if err != nil {
			_ = os.close(backing)
		}
		oh := new(_Overlay_Handle, o.allocator) or_return
		oh^ = {is_dir = false, path = norm, backing = backing}
		return oh, nil
	}

	if _overlay_has_virtual_dir(o, norm) {
		oh := new(_Overlay_Handle, o.allocator) or_return
		oh^ = {is_dir = true, path = norm}
		return oh, nil
	}
	return nil, .Not_Exist
}

@(private="file")
_overlay_close :: proc(data: rawptr, h: rawptr) -> (err: os.Error) {
	o := (^Overlay_VFS)(data)
	oh := (^_Overlay_Handle)(h)
	if oh.backing != nil {
		err = os.close(oh.backing)
	}
	delete(oh.path, o.allocator)
	free(oh, o.allocator)
	return err
}

@(private="file")
_overlay_read_at :: proc(data: rawptr, h: rawptr, p: []byte, offset: i64) -> (int, os.Error) {
	oh := (^_Overlay_Handle)(h)
	if oh.is_dir || oh.backing == nil {
		return 0, .Is_Dir
	}
	return os.read_at(oh.backing, p, offset)
}

@(private="file")
_overlay_stat :: proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	o := (^Overlay_VFS)(data)
	sync.rw_mutex_shared_lock(&o.mu)
	defer sync.rw_mutex_shared_unlock(&o.mu)

	norm := _overlay_resolve(o, dir, path) or_return
	defer delete(norm, o.allocator)

	for m in o.mounts {
		sub, ok := _mount_subpath(m, norm)
		if !ok {
			continue
		}
		mfi, serr := os.stat(sub, allocator, vfs = m.root)
		if serr == .Not_Exist {
			continue
		}
		if serr != nil {
			return {}, serr
		}
		if rerr := _overlay_rewrite_info(&mfi, norm, allocator); rerr != nil {
			os.file_info_delete(mfi, allocator)
			return {}, rerr
		}
		return mfi, nil
	}

	if _overlay_has_virtual_dir(o, norm) {
		return _overlay_virtual_dir_info(norm, allocator)
	}
	return {}, .Not_Exist
}

@(private="file")
_overlay_fstat :: proc(data: rawptr, h: rawptr, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	oh := (^_Overlay_Handle)(h)
	if oh.is_dir || oh.backing == nil {
		return _overlay_virtual_dir_info(oh.path, allocator)
	}
	fi = os.fstat(oh.backing, allocator) or_return
	if rerr := _overlay_rewrite_info(&fi, oh.path, allocator); rerr != nil {
		os.file_info_delete(fi, allocator)
		return {}, rerr
	}
	return fi, nil
}

@(private="file")
_overlay_abspath :: proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (res: string, err: os.Error) {
	o := (^Overlay_VFS)(data)
	sync.rw_mutex_shared_lock(&o.mu)
	defer sync.rw_mutex_shared_unlock(&o.mu)

	norm := _overlay_resolve(o, dir, path) or_return
	defer delete(norm, o.allocator)
	if norm == "" {
		return strings.clone("/", allocator)
	}
	return strings.concatenate({"/", norm}, allocator)
}

@(private="file")
_overlay_dir_open :: proc(data: rawptr, dir: rawptr) -> (dh: rawptr, err: os.Error) {
	o := (^Overlay_VFS)(data)
	oh := (^_Overlay_Handle)(dir)
	if !oh.is_dir {
		return nil, .Invalid_Dir
	}

	sync.rw_mutex_shared_lock(&o.mu)
	defer sync.rw_mutex_shared_unlock(&o.mu)

	it := new(_Overlay_Dir_Iter, o.allocator) or_return
	it.entries.allocator = o.allocator
	defer if err != nil {
		_ = _overlay_dir_close(data, it)
	}

	seen := make(map[string]struct{}, 16, o.allocator) or_return
	defer delete(seen)

	for m in o.mounts {
		if sub, ok := _mount_subpath(m, oh.path); ok {
			children, cerr := os.read_all_directory_by_path(sub, o.allocator, vfs = m.root)
			if cerr != nil {
				continue
			}
			for child in children {
				if child.name in seen {
					os.file_info_delete(child, o.allocator)
					continue
				}
				child_norm: string
				if oh.path == "" {
					child_norm = strings.clone(child.name, o.allocator) or_return
				} else {
					child_norm = strings.concatenate({oh.path, "/", child.name}, o.allocator) or_return
				}
				defer delete(child_norm, o.allocator)

				entry := child
				if rerr := _overlay_rewrite_info(&entry, child_norm, o.allocator); rerr != nil {
					os.file_info_delete(entry, o.allocator)
					return nil, rerr
				}
				seen[entry.name] = {}
				append(&it.entries, entry) or_return
			}
			delete(children, o.allocator)
		} else if child_name, aok := _mount_ancestor_child(m, oh.path); aok {
			if child_name in seen {
				continue
			}
			child_norm: string
			if oh.path == "" {
				child_norm = strings.clone(child_name, o.allocator) or_return
			} else {
				child_norm = strings.concatenate({oh.path, "/", child_name}, o.allocator) or_return
			}
			defer delete(child_norm, o.allocator)

			entry := _overlay_virtual_dir_info(child_norm, o.allocator) or_return
			seen[entry.name] = {}
			append(&it.entries, entry) or_return
		}
	}

	slice.sort_by(it.entries[:], proc(a, b: os.File_Info) -> bool {
		return a.name < b.name
	})
	return it, nil
}

@(private="file")
_overlay_dir_next :: proc(data: rawptr, dh: rawptr, allocator: runtime.Allocator) -> (fi: os.File_Info, ok: bool, err: os.Error) {
	it := (^_Overlay_Dir_Iter)(dh)
	if it.index >= len(it.entries) {
		return {}, false, nil
	}
	src := it.entries[it.index]
	it.index += 1
	fi = os.file_info_clone(src, allocator) or_return
	return fi, true, nil
}

@(private="file")
_overlay_dir_close :: proc(data: rawptr, dh: rawptr) -> os.Error {
	o := (^Overlay_VFS)(data)
	it := (^_Overlay_Dir_Iter)(dh)
	for entry in it.entries {
		os.file_info_delete(entry, o.allocator)
	}
	delete(it.entries)
	free(it, o.allocator)
	return nil
}

@(private="file", rodata)
_overlay_vfs_vtable := os.VFS_VTable{
	query     = _overlay_query,
	open      = _overlay_open,
	close     = _overlay_close,
	read_at   = _overlay_read_at,
	stat      = _overlay_stat,
	fstat     = _overlay_fstat,
	abspath   = _overlay_abspath,
	dir_open  = _overlay_dir_open,
	dir_next  = _overlay_dir_next,
	dir_close = _overlay_dir_close,
}
