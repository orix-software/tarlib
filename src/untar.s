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
; The kernel keeps 2 files open per process : the archive and the file
; being extracted are open at the same time, the kernel switches between
; them. The archive is closed only around tar_mkdir_p, then reopened and
; positioned with fseek (its position is kept in 'apos').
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

.segment "BSS"
buf:            .res    BLOCK_SIZE  ; Header / data block
path:           .res    MAX_PATH    ; Path of the current entry (work buffer)
base:           .res    MAX_PATH    ; Absolute destination directory
lastdir:        .res    MAX_PATH    ; Last directory created (avoid closing the archive)
afd:            .res    2           ; Archive fd
ofd:            .res    2           ; Extracted file fd
apos:           .res    4           ; Position in the archive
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

    jsr     archive_open
    bcc     next_entry
    lda     #TAR_ERR_OPEN
return:
    ldx     #$00
    cmp     #$00
    rts

next_entry:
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
    ; Does the file exist ?
    fopen   path, O_RDONLY
    cmp     #$FF
    bne     @exists
    cpx     #$FF
    beq     @create

@exists:
    sta     ofd
    stx     ofd+1
    fclose  (ofd)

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

@create:
    fopen   path, O_CREAT|O_WRONLY
    cmp     #$FF
    bne     @created
    cpx     #$FF
    bne     @created
    lda     #TAR_ERR_CREATE
    jmp     return_error

@created:
    sta     ofd
    stx     ofd+1
    lda     #$01
    sta     ofd_open

@copy_loop:
    lda     remain
    ora     remain+1
    ora     remain+2
    ora     remain+3
    beq     @copy_end

    jsr     read_block
    bcc     @copy_read_ok
    jmp     error_read

@copy_read_ok:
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
    fwrite  buf, (nbytes), 1, ofd
    cmp     nbytes
    bne     @write_error
    cpx     nbytes+1
    bne     @write_error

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

@write_error:
    lda     #TAR_ERR_WRITE
    jmp     return_error

@copy_end:
    fclose  (ofd)
    lda     #$00
    sta     ofd_open
    jmp     next_entry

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
    lda     ofd_open
    beq     @close_archive
    fclose  (ofd)
@close_archive:
    jsr     archive_close
    lda     result
    jmp     return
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
    clc
    rts
.endproc

;----------------------------------------------------------------------
; Close the archive
;----------------------------------------------------------------------
.proc archive_close
    fclose  (afd)
    rts
.endproc

;----------------------------------------------------------------------
; Reopen the archive and go back to 'apos'
; Out: C=0 Ok, C=1 error (A = error code)
;----------------------------------------------------------------------
.proc archive_reopen
    jsr     archive_open
    bcc     seek
    lda     #TAR_ERR_OPEN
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
; The archive is closed during the creation, then reopened.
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

    jmp     archive_reopen

@error:
    ; Reopen the archive to close it in return_error
    jsr     archive_reopen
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
