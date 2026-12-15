;----------------------------------------------------------------------
; tarlib : extract a .tar archive (ustar / GNU tar) into a directory
;
; Based on the untar command (Assinie) :
;   https://github.com/orix-software/untar
;
; C   : unsigned char __fastcall__ untar(const char *tarfile, const char *destdir, unsigned char flags);
; Asm : see include/tarlib.inc (tar_archive, tar_destdir, jsr tar_extract)
;
; Kernel calls go through the orix-sdk macros (fopen, fread, fwrite,
; fclose, fseek, unlink, getcwd, print, crlf). Only mkdir -p drives the
; CH376 directly (tar_mkdir.s).
;
; Two bugs of the kernel 2024.1 (last official release) are avoided here :
; - XCLOSE always frees the first file slot of the process, so closing a
;   second file leaks a slot (fixed in kernel develop, 2025-11). Only one
;   file is open at a time, like untar does : the archive and the extracted
;   file are closed and reopened for each block.
; - XOPEN frees the wrong pointer when the file does not exist (O_RDONLY).
;   The existence of a file is never tested with an fopen that can fail.
; After each reopen, the files are positioned with fseek ('apos' and 'opos').
;----------------------------------------------------------------------

.feature string_escapes

.include "telestrat.inc"
.include "fcntl.inc"
.include "stdio.inc"                ; SEEK_SET
.include "zeropage.inc"

.include "SDK.mac"

TARLIB_INTERNAL = 1
.include "tarlib.inc"

.import popax
.import tar_mkdir_p

.export _untar
.export tar_extract
.export tar_archive
.export tar_destdir

;----------------------------------------------------------------------
; Constants
;----------------------------------------------------------------------
MAX_PATH        = 49                ; Kernel max path length, with the final \0

; ustar header offsets
HDR_NAME        = 0                 ; 100 bytes
HDR_SIZE        = 124               ; 12 bytes, octal
HDR_TYPE        = 156               ; '0' or \0 : file, '5' : directory
HDR_MAGIC       = 257               ; "ustar"
HDR_PREFIX      = 345               ; 155 bytes (long names, not supported)

BLOCK_SIZE      = 512

;----------------------------------------------------------------------
; Variables
;----------------------------------------------------------------------
.segment "DATA"
tar_archive:    .addr   $0000       ; Ptr to the name of the archive
tar_destdir:    .addr   $0000       ; Ptr to the destination directory ($0000 : cwd)

; In DATA and not in BSS : Orix only allocates the size of the file + 256 bytes, so a big BSS is
; outside of the memory of the program and the kernel writes its own mallocs (file pointers) in it
.segment "DATA"
buf:            .res    BLOCK_SIZE  ; Header / data block
path:           .res    MAX_PATH    ; Path of the current entry (work buffer)
base:           .res    MAX_PATH    ; Absolute destination directory
lastdir:        .res    MAX_PATH    ; Last directory created (avoid closing the archive)
afd:            .res    2           ; Archive fd
afd_open:       .res    1           ; $00 : archive closed
ofd:            .res    2           ; Extracted file fd
apos:           .res    4           ; Position in the archive
opos:           .res    4           ; Position in the extracted file
remain:         .res    4           ; Bytes of the current entry still to read
nbytes:         .res    2           ; Bytes to write for the current block
flags:          .res    1
result:         .res    1
ofd_open:       .res    1           ; $00 : ofd closed
slashpos:       .res    1           ; Position of the last '/' in path

.segment "RODATA"
magic:          .byte   "ustar"
str_exists:     .asciiz " : exists, skipped"

.segment "CODE"

;----------------------------------------------------------------------
; C entry point
; unsigned char __fastcall__ untar(const char *tarfile, const char *destdir, unsigned char flags);
;----------------------------------------------------------------------
.proc _untar
    pha                             ; flags
    jsr     popax                   ; destdir
    sta     tar_destdir
    stx     tar_destdir+1
    jsr     popax                   ; tarfile
    sta     tar_archive
    stx     tar_archive+1
    pla
    ; Fall through
.endproc

;----------------------------------------------------------------------
; Asm entry point
; In : A = flags, tar_archive, tar_destdir
; Out: A = result, X = 0, Z=1 if TAR_OK
;----------------------------------------------------------------------
.proc tar_extract
    sta     flags

    lda     #TAR_OK
    sta     result
    sta     ofd_open
    sta     afd_open
    sta     apos
    sta     apos+1
    sta     apos+2
    sta     apos+3

    ; Absolute destination directory -> base
    jsr     build_base
    bcc     @base_ok
    lda     #TAR_ERR_PATH
    bne     return

@base_ok:
    ; Check that the archive exists before creating anything
    jsr     archive_open
    bcc     @archive_ok
    lda     #TAR_ERR_OPEN
    bne     return
@archive_ok:
    jsr     archive_close

    ; Create the destination if needed (the archive must be closed)
    lda     #<base
    ldy     #>base
    jsr     tar_mkdir_p
    bcc     @mkdir_ok
    lda     #TAR_ERR_MKDIR
    bne     return

@mkdir_ok:
    ldx     #$FF
@copy:
    inx
    lda     base,x
    sta     lastdir,x
    bne     @copy

    beq     next_entry              ; Always

return:
    ldx     #$00
    cmp     #$00
    rts

next_entry:
    jsr     archive_ready
    bcc     @archive_ready
    jmp     return_error
@archive_ready:
    jsr     read_block
    bcc     @read_ok
    ; Nothing read : end of the archive without the 2 empty blocks
    cpx     #$00
    beq     end
    jmp     error_format            ; Truncated header : not a tar file

@read_ok:
    lda     buf+HDR_NAME
    beq     end                     ; Empty block : end of the archive

    ; Check the magic
    ldx     #.sizeof(magic)-1
@magic:
    lda     buf+HDR_MAGIC,x
    cmp     magic,x
    beq     @magic_next
    jmp     error_format
@magic_next:
    dex
    bpl     @magic

    jsr     get_size

    ; Long names (prefix) are not supported
    lda     buf+HDR_PREFIX
    beq     @no_prefix
    jmp     error_path
@no_prefix:

    jsr     build_path
    bcc     @path_ok
    jmp     error_path
@path_ok:
    ; X = 0 : the entry is the destination itself ("./"), ignore it
    cpx     #$00
    beq     skip_entry

    lda     buf+HDR_TYPE
    beq     entry_file
    cmp     #'0'
    beq     entry_file
    cmp     #'5'
    beq     entry_dir

skip_entry:
    jsr     skip_data
    bcc     next_entry
    jmp     error_read

end:
    jsr     archive_close
    lda     result
    jmp     return

;----------------------------------------------------------------------
entry_dir:
    jsr     verbose
    jsr     ensure_dir
    bcc     skip_entry              ; Skip the data (size is 0 for a directory)
    jmp     return_error

;----------------------------------------------------------------------
entry_file:
    jsr     verbose

    ; Create the parent directory : cut path at the last '/'
    ldx     #$FF
@strlen:
    inx
    lda     path,x
    bne     @strlen
@find_slash:
    dex                             ; path[0] is '/' : always found
    lda     path,x
    cmp     #'/'
    bne     @find_slash
    stx     slashpos
    cpx     #$00
    beq     @parent_ok              ; Parent is "/"
    lda     #$00
    sta     path,x
    jsr     ensure_dir
    ldx     slashpos
    lda     #'/'
    sta     path,x
    bcc     @parent_ok
    jmp     return_error

@parent_ok:
    ; From here the archive is closed : see the note at the top of the file
    jsr     archive_close

    ; Open or create the file, then read one byte to know if it had a content
    ; (an existing empty file is handled like a new one, nothing is lost).
    ; O_CREAT : this fopen does not fail when the file is missing.
    fopen   path, O_CREAT|O_RDONLY
    jsr     set_ofd
    bcs     @create_error
    fread   buf, 1, 1, ofd
    sta     nbytes
    jsr     ofd_close
    lda     nbytes
    beq     @created

    lda     flags
    and     #TAR_OVERWRITE
    bne     @overwrite

    ; Keep the old file
    lda     #TAR_WARN_EXISTS
    sta     result
    lda     flags
    and     #TAR_VERBOSE
    beq     @skip
    print   str_exists
    crlf
@skip:
    jmp     skip_entry

@overwrite:
    unlink  path

    fopen   path, O_CREAT|O_WRONLY
    jsr     set_ofd
    bcc     @recreated
@create_error:
    lda     #TAR_ERR_CREATE
    jmp     return_error
@recreated:
    jsr     ofd_close

@created:
    lda     #$00
    sta     opos
    sta     opos+1
    sta     opos+2
    sta     opos+3

@copy_loop:
    lda     remain
    ora     remain+1
    ora     remain+2
    ora     remain+3
    bne     @copy_block
    jmp     next_entry

@copy_block:
    jsr     archive_ready
    bcc     @copy_read
    jmp     return_error
@copy_read:
    jsr     read_block
    bcc     @copy_read_ok
    jmp     error_read

@copy_read_ok:
    jsr     archive_close

    ; nbytes = min(remain, 512)
    lda     remain+3
    ora     remain+2
    bne     @full_block
    lda     remain+1
    cmp     #>BLOCK_SIZE
    bcs     @full_block             ; remain >= 512
    sta     nbytes+1
    lda     remain
    sta     nbytes
    jmp     @write

@full_block:
    lda     #<BLOCK_SIZE
    sta     nbytes
    lda     #>BLOCK_SIZE
    sta     nbytes+1

@write:
    ; Append the block
    fopen   path, O_WRONLY
    jsr     set_ofd
    bcs     @write_error

    fseek   ofd, opos, #SEEK_SET
    cmp     #$00                    ; EOK
    bne     @write_error

    fwrite  buf, (nbytes), 1, ofd
    cmp     nbytes
    bne     @write_error
    cpx     nbytes+1
    beq     @written

@write_error:
    lda     #TAR_ERR_WRITE
    jmp     return_error

@written:
    jsr     ofd_close

    ; opos += nbytes
    clc
    lda     opos
    adc     nbytes
    sta     opos
    lda     opos+1
    adc     nbytes+1
    sta     opos+1
    bcc     @remain
    inc     opos+2
    bne     @remain
    inc     opos+3

@remain:
    ; remain -= nbytes
    sec
    lda     remain
    sbc     nbytes
    sta     remain
    lda     remain+1
    sbc     nbytes+1
    sta     remain+1
    lda     remain+2
    sbc     #$00
    sta     remain+2
    lda     remain+3
    sbc     #$00
    sta     remain+3
    jmp     @copy_loop

;----------------------------------------------------------------------
; Errors : close the files and return the code
;----------------------------------------------------------------------
error_format:
    lda     #TAR_ERR_FORMAT
    bne     return_error

error_path:
    lda     #TAR_ERR_PATH
    bne     return_error

error_read:
    lda     #TAR_ERR_READ

return_error:
    sta     result
    jsr     ofd_close
    jsr     archive_close
    lda     result
    jmp     return
.endproc

;----------------------------------------------------------------------
; Store the result of fopen in ofd
; In : AX = result of fopen
; Out: C=0 Ok, C=1 fopen failed
;----------------------------------------------------------------------
.proc set_ofd
    cmp     #$FF
    bne     @ok
    cpx     #$FF
    beq     @end                    ; C=1
@ok:
    sta     ofd
    stx     ofd+1
    lda     #$01
    sta     ofd_open
    clc
@end:
    rts
.endproc

;----------------------------------------------------------------------
; Close the extracted file if it's open
;----------------------------------------------------------------------
.proc ofd_close
    lda     ofd_open
    beq     @end
    fclose  (ofd)
    lda     #$00
    sta     ofd_open
@end:
    rts
.endproc

;----------------------------------------------------------------------
; Print the path of the entry if TAR_VERBOSE
;----------------------------------------------------------------------
.proc verbose
    lda     flags
    and     #TAR_VERBOSE
    beq     @end
    print   path
    crlf
@end:
    rts
.endproc

;----------------------------------------------------------------------
; Open the archive
; Out: C=0 Ok, C=1 error
;----------------------------------------------------------------------
.proc archive_open
    fopen   (tar_archive), O_RDONLY
    sta     afd
    stx     afd+1
    cmp     #$FF
    bne     @ok
    cpx     #$FF
    bne     @ok
    sec
    rts
@ok:
    lda     #$01
    sta     afd_open
    clc
    rts
.endproc

;----------------------------------------------------------------------
; Close the archive if it's open
;----------------------------------------------------------------------
.proc archive_close
    lda     afd_open
    beq     @end
    fclose  (afd)
    lda     #$00
    sta     afd_open
@end:
    rts
.endproc

;----------------------------------------------------------------------
; If the archive is closed, reopen it and go back to 'apos'
; Out: C=0 Ok, C=1 error (A = error code)
;----------------------------------------------------------------------
.proc archive_ready
    lda     afd_open
    bne     @ok
    jsr     archive_open
    bcc     seek
    lda     #TAR_ERR_OPEN
    rts
@ok:
    clc
    rts
.endproc

;----------------------------------------------------------------------
; Set the position of the archive to 'apos'
; Out: C=0 Ok, C=1 error (A = error code)
;----------------------------------------------------------------------
.proc seek
    fseek   afd, apos, #SEEK_SET
    cmp     #$00                    ; EOK
    bne     @error
    clc
    rts
@error:
    lda     #TAR_ERR_READ
    sec
    rts
.endproc

;----------------------------------------------------------------------
; Read one block of the archive in buf
; Out: C=0 : 512 bytes read
;      C=1 : error, X = 0 if nothing was read
;----------------------------------------------------------------------
.proc read_block
    fread   buf, BLOCK_SIZE, 1, afd
    cmp     #<BLOCK_SIZE
    bne     @error
    cpx     #>BLOCK_SIZE
    bne     @error

    ; apos += 512
    clc
    lda     apos+1
    adc     #>BLOCK_SIZE
    sta     apos+1
    bcc     @ok
    inc     apos+2
    bne     @ok
    inc     apos+3
@ok:
    clc
    rts

@error:
    stx     tmp1
    ora     tmp1
    tax                             ; X = 0 if nothing read
    sec
    rts
.endproc

;----------------------------------------------------------------------
; Skip the data of the current entry : apos += round_up(remain, 512)
; Out: C=0 Ok, C=1 error
;----------------------------------------------------------------------
.proc skip_data
    lda     remain
    ora     remain+1
    ora     remain+2
    ora     remain+3
    beq     @end                    ; Nothing to skip

    ; remain += 511
    clc
    lda     remain
    adc     #<(BLOCK_SIZE-1)
    lda     remain+1
    adc     #>(BLOCK_SIZE-1)
    and     #$FE                    ; Round down to a multiple of 512
    sta     tmp1
    lda     remain+2
    adc     #$00
    sta     tmp2
    lda     remain+3
    adc     #$00
    sta     tmp3

    ; apos += remain
    clc
    lda     apos+1
    adc     tmp1
    sta     apos+1
    lda     apos+2
    adc     tmp2
    sta     apos+2
    lda     apos+3
    adc     tmp3
    sta     apos+3

    lda     #$00
    sta     remain
    sta     remain+1
    sta     remain+2
    sta     remain+3

    ; If the archive is closed, archive_ready will do the seek
    lda     afd_open
    beq     @end
    jmp     seek

@end:
    clc
    rts
.endproc

;----------------------------------------------------------------------
; Convert the octal size of the header into remain
;----------------------------------------------------------------------
.proc get_size
    lda     #$00
    sta     remain
    sta     remain+1
    sta     remain+2
    sta     remain+3

    ldy     #$00
@loop:
    lda     buf+HDR_SIZE,y
    cmp     #' '
    beq     @next                   ; Leading spaces (old tar)
    sec
    sbc     #'0'
    cmp     #$08
    bcs     @end                    ; \0, ' ' or not a digit : end
    sta     tmp1

    ldx     #$03
@shift:
    asl     remain
    rol     remain+1
    rol     remain+2
    rol     remain+3
    dex
    bne     @shift

    lda     remain
    ora     tmp1
    sta     remain

@next:
    iny
    cpy     #12
    bne     @loop
@end:
    rts
.endproc

;----------------------------------------------------------------------
; Create a directory (mkdir -p path) if it's not the last one created.
; The archive is closed before the creation (archive_ready reopens it).
; In : path
; Out: C=0 Ok, C=1 error (A = error code)
;----------------------------------------------------------------------
.proc ensure_dir
    ; Same as lastdir ?
    ldx     #$FF
@cmp:
    inx
    lda     path,x
    cmp     lastdir,x
    bne     @create
    cmp     #$00
    bne     @cmp
    clc
    rts

@create:
    jsr     archive_close

    lda     #<path
    ldy     #>path
    jsr     tar_mkdir_p
    bcs     @error

    ldx     #$FF
@copy:
    inx
    lda     path,x
    sta     lastdir,x
    bne     @copy

    clc
    rts

@error:
    lda     #TAR_ERR_MKDIR
    sec
    rts
.endproc

;----------------------------------------------------------------------
; Append the string (ptr1),y to path at index X
; In : ptr1, Y = index in the source, X = length of path
; Out: C=0 Ok, X = new length ; C=1 path too long
;----------------------------------------------------------------------
.proc append
@loop:
    lda     (ptr1),y
    sta     path,x
    beq     @end
    inx
    cpx     #MAX_PATH
    bcs     @end                    ; C=1 : too long
    iny
    bne     @loop
    sec
    rts
@end:
    rts                             ; C=0 if \0 reached (cpx < MAX_PATH)
.endproc

;----------------------------------------------------------------------
; Append a '/' to path at index X if path doesn't end with '/'
; Out: C=0 Ok, C=1 too long
;----------------------------------------------------------------------
.proc append_slash
    lda     #'/'
    cpx     #$00
    beq     @add
    cmp     path-1,x
    beq     @ok
@add:
    sta     path,x
    inx
    cpx     #MAX_PATH
    bcs     @error
    lda     #$00
    sta     path,x
@ok:
    clc
@error:
    rts
.endproc

;----------------------------------------------------------------------
; Remove the trailing '/' of path (length X), keep "/"
; Out: X = new length
;----------------------------------------------------------------------
.proc strip_slash
@loop:
    cpx     #$02
    bcc     @end
    lda     path-1,x
    cmp     #'/'
    bne     @end
    dex
    lda     #$00
    sta     path,x
    beq     @loop
@end:
    rts
.endproc

;----------------------------------------------------------------------
; Build the absolute destination directory in base
; Out: C=0 Ok, C=1 path too long
;----------------------------------------------------------------------
.proc build_base
    ldx     #$00
    stx     path

    lda     tar_destdir
    sta     ptr1
    ora     tar_destdir+1
    beq     @cwd
    lda     tar_destdir+1
    sta     ptr1+1

    ldy     #$00
    lda     (ptr1),y
    beq     @cwd
    cmp     #'/'
    beq     @dest                   ; Absolute

    ; Relative : cwd + '/' + destdir
    jsr     copy_cwd
    bcs     @error
    jsr     append_slash
    bcs     @error
    lda     tar_destdir
    sta     ptr1
    lda     tar_destdir+1
    sta     ptr1+1

@dest:
    ldy     #$00
    jsr     append
    bcc     @done
@error:
    rts

@cwd:
    jsr     copy_cwd
    bcs     @error

@done:
    jsr     strip_slash

    ldx     #$FF
@copy:
    inx
    lda     path,x
    sta     base,x
    bne     @copy
    clc
    rts

copy_cwd:
    getcwd  ptr1
    ldx     #$00
    ldy     #$00
    jmp     append
.endproc

;----------------------------------------------------------------------
; Build the absolute path of the entry : base + '/' + name
; Leading "./" and '/' of the name are removed, trailing '/' too.
; Out: C=0 Ok, X = number of chars of the name (0 : name is empty)
;      C=1 path too long
;----------------------------------------------------------------------
.proc build_path
    ; path = base
    ldx     #$FF
@copy:
    inx
    lda     base,x
    sta     path,x
    bne     @copy

    jsr     append_slash
    bcs     @error
    stx     tmp3                    ; Length before the name

    ; Skip leading "./" and "/"
    ldy     #$00
@skip:
    lda     buf+HDR_NAME,y
    cmp     #'/'
    beq     @skip_one
    cmp     #'.'
    bne     @name
    lda     buf+HDR_NAME+1,y
    cmp     #'/'
    beq     @skip_two
    cmp     #$00
    bne     @name                   ; ".xxx" is a name
@skip_one:                          ; "." alone is skipped too
    iny
    bne     @skip
@skip_two:
    iny
    iny
    bne     @skip

@name:
    lda     #<buf
    sta     ptr1
    lda     #>buf
    sta     ptr1+1
    jsr     append
    bcs     @error

    jsr     strip_slash

    ; Length of the name
    txa
    sec
    sbc     tmp3
    bcs     @len
    lda     #$00                    ; Name empty and the '/' was removed
@len:
    tax
    clc
@error:
    rts
.endproc
