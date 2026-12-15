# Generated-file file system

A read-only virtual file system (VFS) whose files are generated when they're opened, like Linux's
`/proc`, used through the ordinary `core:os` procedures:

- `/os`, `/cpu` and `/mem` describe the machine, from `core:sys/info`.
- `/self` describes this process.
- `/procs` is a directory with an entry for each running process.

`core:os` procedures that take a path, like `os.read_entire_file` and `os.read_all_directory_by_path`,
also take an optional `vfs` argument: the root of a file system to resolve the path in. A VFS is a
set of procedures, an `os.VFS_VTable`, that `core:os` calls instead of the OS.

`info_vfs.odin` is the VFS; `main.odin` reads each file and lists the first few processes.

## Requirements

- An [Odin compiler](https://odin-lang.org/download/) whose `core:os` has the VFS layer
  (`os.VFS_VTable`, `os.vfs_root_init`).
- A terminal or command prompt to run the application.

## Usage

```bash
odin run .
```

It prints each file and the first few processes; the values depend on your machine:

```
VFS "info" capabilities: bit_set[VFS_Capability; u32]{Read, Random_Read, Dirs}

[/os]
platform: Windows
...

[/cpu]
name: AMD Ryzen 9 5950X 16-Core Processor
cores_physical: 16
cores_logical: 32
...

[/mem]
total_ram: 68622929920
...

[/self]
pid: 36448
...

[/procs] 387 processes
  /procs/0
  /procs/4
  ...
```
