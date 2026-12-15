# Overlay file system

A virtual file system (VFS) that mounts other file systems on top of each other by priority, the
way a game layers mods over its base assets. A file in a higher mount hides the same path in a lower
one, and a mount can sit under a prefix.

`core:os` procedures that take a path, like `os.read_entire_file` and `os.walker_create`, also take
an optional `vfs` argument: the root of a file system to resolve the path in. A VFS is a set of
procedures, an `os.VFS_VTable`, that `core:os` calls instead of the OS. The mounts here are other
VFS roots: two zip archives, opened with `zip.to_file`, and an OS directory.

`overlay_vfs.odin` is the VFS; `main.odin` builds the two archives in memory, writes a file to a
temporary directory, mounts all three and reads every file through the overlay:

| Priority | Mounted under | Contents |
|---|---|---|
| 1 | `/` | base archive: `config.ini`, `textures/hero.txt`, `shaders/basic.txt` |
| 10 | `/textures` | style archive: `hero.txt`, `ui.txt` |
| 100 | `/` | OS directory: `config.ini` |

## Requirements

- An [Odin compiler](https://odin-lang.org/download/) whose `core:os` has the VFS layer
  (`os.VFS_VTable`, `os.vfs_root_init`).
- A terminal or command prompt to run the application.

## Usage

```bash
odin run .
```

It prints which mount each file comes from: `config.ini` from the OS directory, `textures/` from the
style archive, and the rest from the base archive:

```
VFS "overlay" capabilities: bit_set[VFS_Capability; u32]{Read, Dirs}

/config.ini          -> theme = modded
/shaders/basic.txt   -> shader: base
/textures/hero.txt   -> hero: style_one override
/textures/ui.txt     -> ui: style_one addition
```
