package mem_vfs

import "base:runtime"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

Mem_VFS :: struct {
	allocator:   runtime.Allocator,
	mu:          sync.RW_Mutex,
	nodes:       map[string]^_Mem_Node,
	root_handle: _Mem_Handle,
	root_file:   os.VFS_File,
}

@(private="file")
_Mem_Node :: struct {
	path:     string,
	is_dir:   bool,
	mode:     os.Permissions,
	mtime:    time.Time,
	refs:     int,
	data:     [dynamic]u8,
	children: [dynamic]string,
}

@(private="file")
_Mem_Handle :: struct {
	node:  ^_Mem_Node,
	flags: os.File_Flags,
}

@(private="file")
_Mem_Dir_Iter :: struct {
	entries: [dynamic]string,
	index:   int,
}

@(require_results)
init :: proc(m: ^Mem_VFS, allocator := context.allocator) -> (root: ^os.File, err: os.Error) {
	m^ = {allocator = allocator}
	m.nodes = make(map[string]^_Mem_Node, 16, allocator) or_return
	defer if err != nil {
		destroy(m)
	}
	root_node := _mem_node_new(m, "", true) or_return
	m.nodes[root_node.path] = root_node
	m.root_handle = {node = root_node, flags = {.Read}}
	return os.vfs_root_init(&m.root_file, &_mem_vfs_vtable, m, &m.root_handle), nil
}

destroy :: proc(m: ^Mem_VFS) {
	for _, node in m.nodes {
		_mem_node_release(m, node)
	}
	delete(m.nodes)
	m^ = {}
}

@(private="file")
_mem_node_new :: proc(m: ^Mem_VFS, path: string, is_dir: bool) -> (node: ^_Mem_Node, err: runtime.Allocator_Error) {
	node = new(_Mem_Node, m.allocator) or_return
	defer if err != nil {
		free(node, m.allocator)
	}
	node.path = strings.clone(path, m.allocator) or_return
	node.is_dir = is_dir
	node.mode = os.Permissions_Default_Directory if is_dir else os.Permissions_Default_File
	node.mtime = time.now()
	node.refs = 1
	node.data.allocator = m.allocator
	node.children.allocator = m.allocator
	return node, nil
}

@(private="file")
_mem_node_release :: proc(m: ^Mem_VFS, node: ^_Mem_Node) {
	if node == nil {
		return
	}
	node.refs -= 1
	if node.refs > 0 {
		return
	}
	delete(node.path, m.allocator)
	delete(node.data)
	delete(node.children)
	free(node, m.allocator)
}

@(private="file")
_mem_parent_path :: proc(path: string) -> string {
	idx := strings.last_index_byte(path, '/')
	if idx < 0 {
		return ""
	}
	return path[:idx]
}

@(private="file")
_mem_base_name :: proc(path: string) -> string {
	idx := strings.last_index_byte(path, '/')
	if idx < 0 {
		return path
	}
	return path[idx + 1:]
}

@(private="file")
_mem_add_child :: proc(parent: ^_Mem_Node, child: string) -> runtime.Allocator_Error {
	for c in parent.children {
		if c == child {
			return nil
		}
	}
	_, err := append(&parent.children, child)
	return err
}

@(private="file")
_mem_remove_child :: proc(parent: ^_Mem_Node, child: string) {
	for c, i in parent.children {
		if c == child {
			ordered_remove(&parent.children, i)
			return
		}
	}
}

@(private="file")
_mem_resolve :: proc(m: ^Mem_VFS, dir: rawptr, path: string) -> (norm: string, err: os.Error) {
	dh := (^_Mem_Handle)(dir)
	if dh == nil || dh.node == nil || !dh.node.is_dir {
		return "", .Invalid_Dir
	}
	return os.vfs_resolve_subpath(dh.node.path, path, m.allocator)
}

@(private="file")
_mem_fill_info :: proc(node: ^_Mem_Node, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	fullpath: string
	if node.path == "" {
		fullpath = strings.clone("/", allocator) or_return
	} else {
		fullpath = strings.concatenate({"/", node.path}, allocator) or_return
	}
	name := "/" if node.path == "" else fullpath[len(fullpath) - len(_mem_base_name(node.path)):]
	return {
		fullpath          = fullpath,
		name              = name,
		size              = 0 if node.is_dir else i64(len(node.data)),
		mode              = node.mode,
		type              = .Directory if node.is_dir else .Regular,
		modification_time = node.mtime,
	}, nil
}

@(private="file")
_mem_query :: proc(data: rawptr) -> os.VFS_Info {
	return {
		name            = "mem",
		capabilities    = {.Read, .Write, .Random_Read, .Random_Write, .Create, .Delete, .Rename, .Dirs, .Zero_Range},
		lookback_window = -1,
	}
}

@(private="file")
_mem_open :: proc(data: rawptr, dir: rawptr, path: string, flags: os.File_Flags, perm: os.Permissions) -> (h: rawptr, err: os.Error) {
	m := (^Mem_VFS)(data)
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	norm := _mem_resolve(m, dir, path) or_return
	defer delete(norm, m.allocator)

	wants_write := (.Write in flags) || (.Create in flags) || (.Trunc in flags) || (.Append in flags)
	node, exists := m.nodes[norm]
	switch {
	case exists && .Create in flags && .Excl in flags:
		return nil, .Exist
	case exists && wants_write:
		if node.is_dir {
			return nil, .Is_Dir
		}
		if .Trunc in flags {
			clear(&node.data)
			node.mtime = time.now()
		}
	case exists:
	case .Create not_in flags:
		return nil, .Not_Exist
	case norm == "":
		return nil, .Is_Dir
	case:
		parent, pok := m.nodes[_mem_parent_path(norm)]
		if !pok {
			return nil, .Not_Exist
		}
		if !parent.is_dir {
			return nil, .Invalid_Dir
		}
		node = _mem_node_new(m, norm, false) or_return
		if perm != {} {
			node.mode = perm
		}
		m.nodes[node.path] = node
		if cerr := _mem_add_child(parent, node.path); cerr != nil {
			delete_key(&m.nodes, node.path)
			_mem_node_release(m, node)
			return nil, cerr
		}
	}

	mh := new(_Mem_Handle, m.allocator) or_return
	node.refs += 1
	mh^ = {node = node, flags = flags}
	return mh, nil
}

@(private="file")
_mem_close :: proc(data: rawptr, h: rawptr) -> os.Error {
	m := (^Mem_VFS)(data)
	mh := (^_Mem_Handle)(h)
	sync.rw_mutex_lock(&m.mu)
	_mem_node_release(m, mh.node)
	free(mh, m.allocator)
	sync.rw_mutex_unlock(&m.mu)
	return nil
}

@(private="file")
_mem_read_at :: proc(data: rawptr, h: rawptr, p: []byte, offset: i64) -> (int, os.Error) {
	m := (^Mem_VFS)(data)
	mh := (^_Mem_Handle)(h)
	if offset < 0 {
		return 0, .Invalid_Offset
	}
	sync.rw_mutex_shared_lock(&m.mu)
	defer sync.rw_mutex_shared_unlock(&m.mu)

	if mh.node.is_dir {
		return 0, .Is_Dir
	}
	if offset >= i64(len(mh.node.data)) {
		return 0, .EOF
	}
	return copy(p, mh.node.data[offset:]), nil
}

@(private="file")
_mem_write_at :: proc(data: rawptr, h: rawptr, p: []byte, offset: i64) -> (n: int, err: os.Error) {
	m := (^Mem_VFS)(data)
	mh := (^_Mem_Handle)(h)
	if offset < 0 {
		return 0, .Invalid_Offset
	}
	if .Write not_in mh.flags && .Append not_in mh.flags {
		return 0, .Permission_Denied
	}
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	if mh.node.is_dir {
		return 0, .Is_Dir
	}
	end := offset + i64(len(p))
	if end > i64(len(mh.node.data)) {
		resize(&mh.node.data, int(end)) or_return
	}
	n = copy(mh.node.data[offset:], p)
	mh.node.mtime = time.now()
	return n, nil
}

@(private="file")
_mem_truncate :: proc(data: rawptr, h: rawptr, size: i64) -> os.Error {
	m := (^Mem_VFS)(data)
	mh := (^_Mem_Handle)(h)
	if size < 0 {
		return .Invalid_Offset
	}
	if .Write not_in mh.flags && .Append not_in mh.flags {
		return .Permission_Denied
	}
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	if mh.node.is_dir {
		return .Is_Dir
	}
	resize(&mh.node.data, int(size)) or_return
	mh.node.mtime = time.now()
	return nil
}

@(private="file")
_mem_zero_range :: proc(data: rawptr, h: rawptr, offset, length: i64) -> os.Error {
	m := (^Mem_VFS)(data)
	mh := (^_Mem_Handle)(h)
	if offset < 0 || length < 0 {
		return .Invalid_Offset
	}
	if .Write not_in mh.flags && .Append not_in mh.flags {
		return .Permission_Denied
	}
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	if mh.node.is_dir {
		return .Is_Dir
	}
	end := offset + length
	if end > i64(len(mh.node.data)) {
		resize(&mh.node.data, int(end)) or_return
	}
	runtime.mem_zero(raw_data(mh.node.data[offset:]), int(length))
	mh.node.mtime = time.now()
	return nil
}

@(private="file")
_mem_stat :: proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	m := (^Mem_VFS)(data)
	sync.rw_mutex_shared_lock(&m.mu)
	defer sync.rw_mutex_shared_unlock(&m.mu)

	norm := _mem_resolve(m, dir, path) or_return
	defer delete(norm, m.allocator)
	node, ok := m.nodes[norm]
	if !ok {
		return {}, .Not_Exist
	}
	return _mem_fill_info(node, allocator)
}

@(private="file")
_mem_fstat :: proc(data: rawptr, h: rawptr, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	m := (^Mem_VFS)(data)
	sync.rw_mutex_shared_lock(&m.mu)
	defer sync.rw_mutex_shared_unlock(&m.mu)
	return _mem_fill_info((^_Mem_Handle)(h).node, allocator)
}

@(private="file")
_mem_mkdir :: proc(data: rawptr, dir: rawptr, path: string, perm: os.Permissions) -> os.Error {
	m := (^Mem_VFS)(data)
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	norm := _mem_resolve(m, dir, path) or_return
	defer delete(norm, m.allocator)
	if _, exists := m.nodes[norm]; exists {
		return .Exist
	}
	parent, pok := m.nodes[_mem_parent_path(norm)]
	if !pok {
		return .Not_Exist
	}
	if !parent.is_dir {
		return .Invalid_Dir
	}
	node := _mem_node_new(m, norm, true) or_return
	if perm != {} {
		node.mode = perm
	}
	m.nodes[node.path] = node
	if cerr := _mem_add_child(parent, node.path); cerr != nil {
		delete_key(&m.nodes, node.path)
		_mem_node_release(m, node)
		return cerr
	}
	return nil
}

@(private="file")
_mem_remove :: proc(data: rawptr, dir: rawptr, path: string) -> os.Error {
	m := (^Mem_VFS)(data)
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	norm := _mem_resolve(m, dir, path) or_return
	defer delete(norm, m.allocator)
	if norm == "" || norm == (^_Mem_Handle)(dir).node.path {
		return .Permission_Denied
	}
	node, ok := m.nodes[norm]
	if !ok {
		return .Not_Exist
	}
	if node.is_dir && len(node.children) > 0 {
		return .Invalid_Dir
	}
	if parent, pok := m.nodes[_mem_parent_path(norm)]; pok {
		_mem_remove_child(parent, node.path)
	}
	delete_key(&m.nodes, node.path)
	_mem_node_release(m, node)
	return nil
}

@(private="file")
_mem_rename :: proc(data: rawptr, old_dir: rawptr, old_path: string, new_dir: rawptr, new_path: string) -> os.Error {
	m := (^Mem_VFS)(data)
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	old_norm := _mem_resolve(m, old_dir, old_path) or_return
	defer delete(old_norm, m.allocator)
	new_norm := _mem_resolve(m, new_dir, new_path) or_return
	defer delete(new_norm, m.allocator)

	if old_norm == "" || new_norm == "" {
		return .Invalid_Path
	}
	if old_norm == new_norm {
		return nil
	}
	node, ok := m.nodes[old_norm]
	if !ok {
		return .Not_Exist
	}
	if node.is_dir && strings.has_prefix(new_norm, old_norm) && len(new_norm) > len(old_norm) && new_norm[len(old_norm)] == '/' {
		return .Invalid_Path
	}
	dst_parent, dpok := m.nodes[_mem_parent_path(new_norm)]
	if !dpok {
		return .Not_Exist
	}
	if !dst_parent.is_dir {
		return .Invalid_Dir
	}
	if existing, eok := m.nodes[new_norm]; eok {
		if existing.is_dir {
			return .Is_Dir
		}
		_mem_remove_child(dst_parent, existing.path)
		delete_key(&m.nodes, existing.path)
		_mem_node_release(m, existing)
	}

	to_move := make([dynamic]^_Mem_Node, m.allocator) or_return
	defer delete(to_move)
	append(&to_move, node) or_return
	if node.is_dir {
		prefix := strings.concatenate({old_norm, "/"}, m.allocator) or_return
		defer delete(prefix, m.allocator)
		for p, n in m.nodes {
			if strings.has_prefix(p, prefix) {
				append(&to_move, n) or_return
			}
		}
	}

	if old_parent, opok := m.nodes[_mem_parent_path(old_norm)]; opok {
		_mem_remove_child(old_parent, node.path)
	}
	for n in to_move {
		delete_key(&m.nodes, n.path)
	}
	for n in to_move {
		suffix := n.path[len(old_norm):]
		updated := strings.concatenate({new_norm, suffix}, m.allocator) or_return
		delete(n.path, m.allocator)
		n.path = updated
		m.nodes[n.path] = n
	}
	for n in to_move {
		if n.is_dir {
			clear(&n.children)
		}
	}
	for n in to_move {
		if n == node {
			_ = _mem_add_child(dst_parent, n.path)
		} else if p, pok := m.nodes[_mem_parent_path(n.path)]; pok {
			_ = _mem_add_child(p, n.path)
		}
	}
	return nil
}

@(private="file")
_mem_abspath :: proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (res: string, err: os.Error) {
	m := (^Mem_VFS)(data)
	sync.rw_mutex_shared_lock(&m.mu)
	defer sync.rw_mutex_shared_unlock(&m.mu)

	norm := _mem_resolve(m, dir, path) or_return
	defer delete(norm, m.allocator)
	if norm == "" {
		return strings.clone("/", allocator)
	}
	return strings.concatenate({"/", norm}, allocator)
}

@(private="file")
_mem_dir_open :: proc(data: rawptr, dir: rawptr) -> (dh: rawptr, err: os.Error) {
	m := (^Mem_VFS)(data)
	node := (^_Mem_Handle)(dir).node
	if !node.is_dir {
		return nil, .Invalid_Dir
	}
	sync.rw_mutex_shared_lock(&m.mu)
	defer sync.rw_mutex_shared_unlock(&m.mu)

	it := new(_Mem_Dir_Iter, m.allocator) or_return
	it.entries.allocator = m.allocator
	defer if err != nil {
		_ = _mem_dir_close(data, it)
	}
	reserve(&it.entries, len(node.children)) or_return
	for child in node.children {
		append(&it.entries, strings.clone(child, m.allocator) or_return) or_return
	}
	slice.sort(it.entries[:])
	return it, nil
}

@(private="file")
_mem_dir_next :: proc(data: rawptr, dh: rawptr, allocator: runtime.Allocator) -> (fi: os.File_Info, ok: bool, err: os.Error) {
	m := (^Mem_VFS)(data)
	it := (^_Mem_Dir_Iter)(dh)
	sync.rw_mutex_shared_lock(&m.mu)
	defer sync.rw_mutex_shared_unlock(&m.mu)

	for it.index < len(it.entries) {
		path := it.entries[it.index]
		it.index += 1
		if node, exists := m.nodes[path]; exists {
			fi = _mem_fill_info(node, allocator) or_return
			return fi, true, nil
		}
	}
	return {}, false, nil
}

@(private="file")
_mem_dir_close :: proc(data: rawptr, dh: rawptr) -> os.Error {
	m := (^Mem_VFS)(data)
	it := (^_Mem_Dir_Iter)(dh)
	for e in it.entries {
		delete(e, m.allocator)
	}
	delete(it.entries)
	free(it, m.allocator)
	return nil
}

@(private="file", rodata)
_mem_vfs_vtable := os.VFS_VTable{
	query      = _mem_query,
	open       = _mem_open,
	close      = _mem_close,
	read_at    = _mem_read_at,
	write_at   = _mem_write_at,
	truncate   = _mem_truncate,
	stat       = _mem_stat,
	fstat      = _mem_fstat,
	mkdir      = _mem_mkdir,
	remove     = _mem_remove,
	rename     = _mem_rename,
	abspath    = _mem_abspath,
	dir_open   = _mem_dir_open,
	dir_next   = _mem_dir_next,
	dir_close  = _mem_dir_close,
	zero_range = _mem_zero_range,
}
