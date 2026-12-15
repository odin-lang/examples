# In-memory file system

A writable virtual file system (VFS) that keeps its files and directories in memory, used through
the ordinary `core:os` procedures.

`core:os` procedures that take a path, like `os.open`, `os.write_entire_file` and `os.walker_create`,
also take an optional `vfs` argument: the root of a file system to resolve the path in. A VFS is a
set of procedures, an `os.VFS_VTable`, that `core:os` calls instead of the OS. This one implements
every procedure in the vtable except `flush` and `sync`, which a VFS with nothing to flush can leave
`nil`, so it's the place to start.

`mem_vfs.odin` is the VFS; `main.odin` creates directories and files in it, zeroes and truncates
part of a file, renames one, walks the tree, reads it back and removes it all.

## Requirements

- An [Odin compiler](https://odin-lang.org/download/) whose `core:os` has the VFS layer
  (`os.VFS_VTable`, `os.vfs_root_init`).
- A terminal or command prompt to run the application.

## Usage

```bash
odin run .
```

It prints:

```
VFS "mem" capabilities: bit_set[VFS_Capability; u32]{Read, Write, Random_Read, Random_Write, Create, Delete, Rename, Dirs, Zero_Range}

Tree:
  Directory     0  /notes
  Directory     0  /notes/2026
  Regular       5  /notes/scratch.bin
  Regular      18  /notes/2026/greeting.txt

/notes/2026/greeting.txt: "hello from mem_vfs"
/notes/scratch.bin:       [1, 2, 0, 0, 5]

After remove_all("notes"), exists = false
```
