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

## Limits

- Regular files and directories only : links, devices, long names (`prefix`, GNU `L`) are skipped or rejected.
- Full destination path : 48 chars max (kernel limit), names in 8.3 format (CH376).
- Dates and permissions are not kept.
- Names containing `..` are not filtered : only extract trusted archives.
- Needs a kernel with 2 files open per process (Orix 2023.3 or later).

## How it works

- Kernel calls go through the orix-sdk macros (`fopen`, `fread`, `fwrite`, `fclose`,
  `fseek`, `unlink`, `getcwd`, `print`).
- The archive and the extracted file are open at the same time : the kernel switches between them.
- `mkdir -p` drives the CH376 directly (`src/tar_mkdir.s`) because `XMKDIR` does not handle
  absolute paths nor several levels. The archive is closed around it, then reopened and
  positioned with `fseek`. The last directory created is remembered to avoid this when
  several files go in the same directory.

## Build

```bash
bpm build                     # tarlib.lib, build/usr/share/tarlib/<version>/tarlib.lib
tests/untartest/build.sh      # test binary tests/build/untart : untart file.tar [dir|-] [o]
```

## CI

`.github/workflows/main.yml` (from socket-lib) builds the lib with bpm, builds `untart`,
runs `tests/run.sub` in Oricutron (docker-unit-test roms, xvfb) and checks the extracted
files with `tests/unit-tests/verify.sh`, then publishes the package with bpm.
