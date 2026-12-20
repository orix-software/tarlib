# tarlib

Library for Orix (Oric Atmos + Twilighte board, Telestrat) : extract a `.tar`
archive into a directory, from C or assembly.

Based on the `untar` command (Assinie) : https://github.com/orix-software/untar

## C

```c
#include <tarlib.h>

unsigned char ret;

ret = untar("/home/test.tar", "/usr/share/test", TAR_VERBOSE);   /* absolute destination */
ret = untar("test.tar", "out", TAR_OVERWRITE);                   /* relative to the current directory */
ret = untar("test.tar", NULL, 0);                                /* current directory */
```

Link with `tarlib.lib` : `cl65 -ttelestrat -I tarlib/src/include prog.c tarlib.lib`.

| Flag            | Meaning                                       |
| --------------- | --------------------------------------------- |
| `TAR_OVERWRITE` | Replace existing files (default : skip them)  |
| `TAR_VERBOSE`   | Print the path of each entry                  |

| Return            | Value | Meaning                                         |
| ----------------- | ----- | ----------------------------------------------- |
| `TAR_OK`          | 0     | Extracted                                       |
| `TAR_ERR_OPEN`    | 1     | Can not open (or reopen) the archive            |
| `TAR_ERR_FORMAT`  | 2     | Not a tar archive                               |
| `TAR_ERR_PATH`    | 3     | Destination path too long (48 chars max)        |
| `TAR_ERR_MKDIR`   | 4     | Can not create a directory                      |
| `TAR_ERR_CREATE`  | 5     | Can not create a file                           |
| `TAR_ERR_WRITE`   | 6     | Write error (disk full ?)                       |
| `TAR_ERR_READ`    | 7     | Truncated archive or seek error                 |
| `TAR_WARN_EXISTS` | 8     | Extracted, but existing files were skipped      |
| `TAR_ERR_MEMORY`  | 9     | Not enough memory                               |

## Assembly

```asm
.include "tarlib.inc"

    lda     #<archive
    sta     tar_archive
    lda     #>archive
    sta     tar_archive+1
    lda     #<dest              ; $0000 : current directory
    sta     tar_destdir
    lda     #>dest
    sta     tar_destdir+1
    lda     #TAR_VERBOSE
    jsr     tar_extract         ; A = result, Z=1 if TAR_OK
```

`tar_archive` and `tar_destdir` are `ptr2` and `ptr1` of cc65 : write the second one last if you use
`ptr1` to compute the first.

## Memory

Since the version 2027.1, the library has no variable of its own (no `DATA`, no `BSS`) :

- It can be linked in a ROM, and several programs can use the same code.
- It allocates 660 bytes with `XMALLOC` at the beginning of `untar`, and frees them at the end.
- Its other variables are in the zero page of cc65 : `sreg`, `regsave`, `ptr1` to `ptr4` and `tmp1` to
  `tmp4` are modified, the stack pointer and `regbank` are restored. An assembly program without
  the cc65 runtime must export these symbols.

## Limits

- Regular files and directories only : links, devices, long names (`prefix`, GNU `L`) are skipped or rejected.
- Full destination path : 48 chars max (kernel limit), names in 8.3 format (CH376).
- Dates and permissions are not kept.
- Names containing `..` are not filtered : only extract trusted archives.
- An existing empty file is handled like a missing one : it is filled, without `TAR_WARN_EXISTS`.
- Tested with the kernels 2024.1 and 2025.X.

## How it works

- Kernel calls go through the orix-sdk macros (`fopen`, `fread`, `fwrite`, `fclose`,
  `fseek`, `unlink`, `getcwd`, `print`).
- Only one file is open at a time : the archive and the extracted file are closed and reopened
  for each 512 bytes block. The kernel 2024.1 leaks a file slot when a second file is closed.
- The existence of a file is tested with `fopen` + `O_CREAT` and a one byte `fread` : in the
  kernel 2024.1 an `fopen` (`O_RDONLY`) on a missing file leaks memory.
- `mkdir -p` drives the CH376 directly (`src/tar_mkdir.s`) because `XMKDIR` does not handle
  absolute paths nor several levels. The archive is closed before it. The last directory
  created is remembered to avoid this when several files go in the same directory.

## Build

```bash
bpm build                     # tarlib.lib, build/usr/share/tarlib/<version>/tarlib.lib
tests/untartest/build.sh      # test binary tests/build/untart : untart file.tar [dir|-] [o]
```

## CI

`.github/workflows/main.yml` (from socket-lib) builds the lib with bpm, builds `untart`,
runs `tests/run.sub` in Oricutron (docker-unit-test roms, xvfb) and checks the extracted
files with `tests/unit-tests/verify.sh`, then publishes the package with bpm.

All the tests run in one process (`untart unittest`) : the kernel 2024.1 crashes, depending on the size
of the binary, when `submit` starts several programs. It works with the kernels 2025.X.
