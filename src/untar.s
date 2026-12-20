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
;
; The library can be in a ROM : nothing is written in CODE, RODATA, DATA or BSS.
; - The buffers are in one block of BLOCK_LENGTH bytes : XMALLOC at the beginning of
;   tar_extract, XFREE at its end.
; - The variables are in the zero page of cc65 : c_sp and regbank are restored at the end.
;   sreg, regsave, ptr1-4 and tmp1-4 are modified, like in any function called from C.
;----------------------------------------------------------------------

.feature string_escapes
.macpack longbranch

.include "telestrat.inc"
.include "zeropage.inc"
.include "fcntl.inc"
.include "stdio.inc"                ; SEEK_SET

.include "SDK.mac"

TARLIB_INTERNAL = 1
.include "tarlib.inc"

.import tar_mkdir_p

.export tar_extract

;----------------------------------------------------------------------
; Constants
;----------------------------------------------------------------------
MAX_PATH        = 49                ; Kernel max path length, with the final \0

; ustar header offsets
HDR_NAME        = 0                 ; 100 bytes
HDR_SIZE        = 124               ; 12 bytes, octal
HDR_TYPE        = 156               ; '0' or \0 : file, '5' : directory
HDR_MAGIC       = 257               ; "ustar"
HDR_PREFIX      = 345               ; Prefix of long names

BLOCK_SIZE      = 512

;----------------------------------------------------------------------
; Block allocated by tar_extract
;----------------------------------------------------------------------
; 0 : header / data block (BLOCK_SIZE bytes), ptr : buf
; Then, ptr : mem
M_PATH          = 0                 ; Path of the current entry. Must be 0 : (mem) = path
M_BASE          = MAX_PATH          ; Absolute destination directory
M_LASTDIR       = 2*MAX_PATH        ; Last directory created (avoid closing the archive)
M_RESULT        = 3*MAX_PATH
BLOCK_LENGTH    = BLOCK_SIZE + M_RESULT + 1

;----------------------------------------------------------------------
; Zero page. ptr1 and tmp1 are modified by tar_mkdir_p : only used inside the routines
;----------------------------------------------------------------------
remain          := c_sp             ; 4 bytes, with sreg : bytes of the current entry still to read
apos            := regsave          ; 4 bytes : position in the archive
opos            := regbank          ; 4 bytes : position in the extracted file
nbytes          := regbank+4        ; 2 bytes : bytes to write for the current block
buf             := ptr3
mem             := ptr4
length          := tmp1             ; Length of path
afd             := tmp2             ; Archive, 0 : closed (the first fd of the kernel is 3)
ofd             := tmp3             ; Extracted file, 0 : closed
flags           := tmp4

.assert sreg = c_sp+2, lderror, "remain : sreg must follow c_sp"

; fseek with a fd of 1 byte and a position in zero page
.macro seek_fd fd, position
    lda     position+2
    sta     RESB
    lda     position+3
    sta     RESB+1
    lda     fd
    sta     RES
    lda     #$00
    sta     RES+1
    lda     position
    ldy     position+1
    ldx     #SEEK_SET
    .byte   $00, XFSEEK
.endmacro

.segment "RODATA"
magic:          .byte   "ustar"
MAGIC_LENGTH    = * - magic
str_exists:     .asciiz " : exists, skipped"

.segment "CODE"

;----------------------------------------------------------------------
; Asm entry point
; In : A = flags, tar_archive (ptr2), tar_destdir (ptr1)
; Out: A = result, X = 0, Z=1 if TAR_OK
;----------------------------------------------------------------------
.proc tar_extract
    sta     flags

    lda     c_sp
    pha
    lda     c_sp+1
    pha
    ldx     #regbanksize-1
@save:
    lda     regbank,x
    pha
    dex
    bpl     @save

    malloc  BLOCK_LENGTH
    cpy     #$00
    bne     @allocated
    lda     #TAR_ERR_MEMORY
    bne     @restore                ; Always

@allocated:
    sta     buf
    sty     buf+1
    sta     mem
    iny
    iny                             ; + BLOCK_SIZE
    sty     mem+1

    jsr     extract
    pha
    lda     buf
    ldy     buf+1
    .byte   $00, XFREE
    pla

@restore:
    tay
    ldx     #$00
@load:
    pla
    sta     regbank,x
    inx
    cpx     #regbanksize
    bne     @load
    pla
    sta     c_sp+1
    pla
    sta     c_sp
    ldx     #$00
    tya                             ; Z
    rts
.endproc

;----------------------------------------------------------------------
; Out: A = result
;----------------------------------------------------------------------
.proc extract
    lda     #TAR_OK
    ldy     #M_RESULT
    sta     (mem),y
    sta     ofd
    sta     afd
    ldx     #$03
@clear:
    sta     apos,x
    dex
    bpl     @clear

    ; Absolute destination directory -> base
    jsr     build_base
    bcc     @base_ok
    lda     #TAR_ERR_PATH
    rts

@base_ok:
    ; Check that the archive exists before creating anything
    jsr     archive_open
    bcc     @archive_ok
    lda     #TAR_ERR_OPEN
    rts
@archive_ok:
    jsr     archive_close

    ; Create the destination if needed (the archive must be closed). path is still equal to base
    jsr     make_path
    bcc     @mkdir_ok
    lda     #TAR_ERR_MKDIR
    rts
@mkdir_ok:
    lda     #M_LASTDIR
    jsr     copy_path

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
    ldy     #HDR_NAME
    lda     (buf),y
    beq     end                     ; Empty block : end of the archive

    ; Check the magic and the prefix : second half of the header
    inc     buf+1
    ldy     #<HDR_PREFIX
    lda     (buf),y
    sta     tmp1
    ldx     #MAGIC_LENGTH-1
    ldy     #<HDR_MAGIC+MAGIC_LENGTH-1
@magic:
    lda     (buf),y
    cmp     magic,x
    bne     @magic_end
    dey
    dex
    bpl     @magic
@magic_end:
    dec     buf+1
    txa
    bpl     error_format            ; Stopped before the end

    ; Long names (prefix) are not supported
    lda     tmp1
    bne     error_path

    jsr     get_size
    jsr     build_path
    bcs     error_path
    ; The entry is the destination itself ("./") : ignore it
    beq     skip_entry

    ldy     #HDR_TYPE
    lda     (buf),y
    beq     entry_file
    cmp     #'0'
    beq     entry_file
    cmp     #'5'
    beq     entry_dir

skip_entry:
    jsr     skip_data
    bcc     next_entry
    bcs     error_read              ; Always

end:
    jsr     archive_close
    ldy     #M_RESULT
    lda     (mem),y
    rts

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
    pha
    jsr     ofd_close
    jsr     archive_close
    pla
    rts

;----------------------------------------------------------------------
entry_dir:
    jsr     verbose
    jsr     ensure_dir
    bcc     skip_entry              ; Skip the data (size is 0 for a directory)
    bcs     return_error            ; Always

;----------------------------------------------------------------------
entry_file:
    jsr     verbose

    ; Create the parent directory : cut path at the last '/'
    ldy     length
@find_slash:
    dey                             ; path[0] is '/' : always found
    lda     (mem),y
    cmp     #'/'
    bne     @find_slash
    tya
    beq     @parent_ok              ; Parent is "/"
    pha
    lda     #$00
    sta     (mem),y
    jsr     ensure_dir
    tax
    pla
    tay
    lda     #'/'
    sta     (mem),y
    txa
    bcs     return_error

@parent_ok:
    ; From here the archive is closed : see the note at the top of the file
    jsr     archive_close

    ; Open or create the file, then read one byte to know if it had a content
    ; (an existing empty file is handled like a new one, nothing is lost).
    ; O_CREAT : this fopen does not fail when the file is missing.
    ldy     #O_CREAT|O_RDONLY
    jsr     ofd_open
    bcs     @create_error
    fread   (buf), 1, 1, ofd
    pha
    jsr     ofd_close
    pla
    beq     @created

    lda     flags
    and     #TAR_OVERWRITE
    bne     @overwrite

    ; Keep the old file
    lda     #TAR_WARN_EXISTS
    ldy     #M_RESULT
    sta     (mem),y
    lda     flags
    and     #TAR_VERBOSE
    beq     @skip
    print   str_exists
    crlf
@skip:
    jmp     skip_entry

@overwrite:
    unlink  (mem)
    ldy     #O_CREAT|O_WRONLY
    jsr     ofd_open
    bcc     @recreated
@create_error:
    lda     #TAR_ERR_CREATE
    jne     return_error            ; Always
@recreated:
    jsr     ofd_close

@created:
    lda     #$00
    sta     opos
    sta     opos+1
    sta     opos+2
    sta     opos+3

@copy_loop:
    jsr     test_remain
    bne     @copy_block
    jmp     next_entry

@copy_block:
    jsr     archive_ready
    bcs     @return_error
    jsr     read_block
    lda     #TAR_ERR_READ
    bcs     @return_error
    jsr     archive_close

    ; nbytes = min(remain, 512)
    lda     #<BLOCK_SIZE
    ldx     #>BLOCK_SIZE
    ldy     remain+3
    bne     @write
    ldy     remain+2
    bne     @write
    cpx     remain+1
    bcc     @write
    beq     @write                  ; remain >= 512
    lda     remain
    ldx     remain+1

@write:
    sta     nbytes
    stx     nbytes+1

    ; Append the block
    ldy     #O_WRONLY
    jsr     ofd_open
    bcs     @write_error

    seek_fd ofd, opos
    cmp     #$00                    ; Low byte of the position : multiple of 512
    bne     @write_error

    fwrite  (buf), (nbytes), 1, ofd
    cmp     nbytes
    bne     @write_error
    cpx     nbytes+1
    beq     @written

@write_error:
    lda     #TAR_ERR_WRITE
@return_error:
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
    jcs     @copy_loop
    lda     remain+2
    bne     @low
    dec     remain+3
@low:
    dec     remain+2
    jmp     @copy_loop
.endproc

;----------------------------------------------------------------------
; Open path
; In : Y = mode
; Out: C=0 Ok, C=1 fopen failed
;----------------------------------------------------------------------
.proc ofd_open
    lda     mem
    ldx     mem+1
    .byte   $00, XOPEN
    cpx     #$FF                    ; C=1 if X = $FF, the high byte of a fd is 0
    bcs     @end
    sta     ofd
@end:
    rts
.endproc

;----------------------------------------------------------------------
; Close the extracted file if it's open
;----------------------------------------------------------------------
.proc ofd_close
    ldx     #ofd
    bne     close_fd                ; Always
.endproc

;----------------------------------------------------------------------
; Close the archive if it's open
;----------------------------------------------------------------------
.proc archive_close
    ldx     #afd
    ; Fall through
.endproc

; X = address of the fd in zero page
.proc close_fd
    lda     $00,x
    beq     @end
    ldy     #$00
    sty     $00,x
    .byte   $00, XCLOSE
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
    print   (mem)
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
    cpx     #$FF                    ; C=1 if X = $FF
    bcs     @end
    sta     afd
@end:
    rts
.endproc

;----------------------------------------------------------------------
; If the archive is closed, reopen it and go back to 'apos'
; Out: C=0 Ok, C=1 error (A = error code)
;----------------------------------------------------------------------
.proc archive_ready
    lda     afd
    clc
    bne     return
    jsr     archive_open
    bcc     seek
    lda     #TAR_ERR_OPEN
return:
    rts
.endproc

;----------------------------------------------------------------------
; Set the position of the archive to 'apos'
; Out: C=0 Ok, C=1 error (A = error code)
;----------------------------------------------------------------------
.proc seek
    seek_fd afd, apos
    cmp     #$01                    ; Low byte of the position : 0. C=0 if A = 0
    lda     #TAR_ERR_READ
    rts
.endproc

;----------------------------------------------------------------------
; Read one block of the archive in buf
; Out: C=0 : 512 bytes read
;      C=1 : error, X = 0 if nothing was read
;----------------------------------------------------------------------
.proc read_block
    fread   (buf), BLOCK_SIZE, 1, afd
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
; Z=1 if remain = 0
;----------------------------------------------------------------------
.proc test_remain
    lda     remain
    ora     remain+1
    ora     remain+2
    ora     remain+3
    rts
.endproc

;----------------------------------------------------------------------
; Skip the data of the current entry : apos += round_up(remain, 512)
; Out: C=0 Ok, C=1 error
;----------------------------------------------------------------------
.proc skip_data
    jsr     test_remain
    clc
    beq     @end                    ; Nothing to skip

    ; remain += 511, rounded down to a multiple of 512
    lda     remain
    adc     #<(BLOCK_SIZE-1)
    lda     remain+1
    adc     #>(BLOCK_SIZE-1)
    and     #$FE                    ; C is kept
    sta     remain+1
    bcc     @add
    inc     remain+2
    bne     @add
    inc     remain+3

@add:
    clc
    lda     apos+1
    adc     remain+1
    sta     apos+1
    lda     apos+2
    adc     remain+2
    sta     apos+2
    lda     apos+3
    adc     remain+3
    sta     apos+3

    ; If the archive is closed, archive_ready will do the seek
    lda     afd
    jne     seek
    clc
@end:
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

    ldy     #HDR_SIZE
@loop:
    lda     (buf),y
    cmp     #' '
    beq     @next                   ; Leading spaces (old tar)
    sec
    sbc     #'0'
    cmp     #$08
    bcs     @end                    ; \0 or not a digit : end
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
    cpy     #HDR_SIZE+12
    bne     @loop
@end:
    rts
.endproc

;----------------------------------------------------------------------
; ptr1 = mem + A
;----------------------------------------------------------------------
.proc point
    clc
    adc     mem
    sta     ptr1
    lda     mem+1
    adc     #$00
    sta     ptr1+1
    rts
.endproc

;----------------------------------------------------------------------
; Copy path at mem + A
;----------------------------------------------------------------------
.proc copy_path
    jsr     point
    ldy     #$FF
@copy:
    iny
    lda     (mem),y
    sta     (ptr1),y
    bne     @copy
    rts
.endproc

; mkdir -p path. C=1 : error
.proc make_path
    lda     mem
    ldy     mem+1
    jmp     tar_mkdir_p
.endproc

;----------------------------------------------------------------------
; Create a directory (mkdir -p path) if it's not the last one created.
; The archive is closed before the creation (archive_ready reopens it).
; In : path
; Out: C=0 Ok, C=1 error (A = error code)
;----------------------------------------------------------------------
.proc ensure_dir
    ; Same as lastdir ?
    lda     #M_LASTDIR
    jsr     point
    ldy     #$FF
@cmp:
    iny
    lda     (mem),y
    cmp     (ptr1),y
    bne     @create
    cmp     #$00
    bne     @cmp
    clc
    rts

@create:
    jsr     archive_close
    jsr     make_path
    lda     #TAR_ERR_MKDIR
    bcs     @end
    lda     #M_LASTDIR
    jsr     copy_path
    clc
@end:
    rts
.endproc

;----------------------------------------------------------------------
; Append the string (ptr1) to path at the position 'length'
; Out: C=0 Ok, C=1 path too long
; Modify : ptr1
;----------------------------------------------------------------------
.proc append
    ldy     #$00
    lda     (ptr1),y
    ldy     length
    sta     (mem),y
    cmp     #$00                    ; Z was modified by ldy
    beq     @ok
    inc     length
    cpy     #MAX_PATH-1
    beq     @end                    ; C=1 : too long
    jsr     next_char
    jmp     append
@ok:
    clc
@end:
    rts
.endproc

.proc next_char
    inc     ptr1
    bne     @end
    inc     ptr1+1
@end:
    rts
.endproc

;----------------------------------------------------------------------
; Append a '/' to path if path doesn't end with '/'
; Out: C=0 Ok, C=1 too long
;----------------------------------------------------------------------
.proc append_slash
    ldy     length
    beq     @add
    dey
    lda     (mem),y
    cmp     #'/'
    beq     @ok
    iny
@add:
    lda     #'/'
    sta     (mem),y
    iny
    sty     length
    cpy     #MAX_PATH
    bcs     @end
    lda     #$00
    sta     (mem),y
@ok:
    clc
@end:
    rts
.endproc

;----------------------------------------------------------------------
; Remove the trailing '/' of path, keep "/"
;----------------------------------------------------------------------
.proc strip_slash
@loop:
    ldy     length
    cpy     #$02
    bcc     @end
    dey
    lda     (mem),y
    cmp     #'/'
    bne     @end
    lda     #$00
    sta     (mem),y
    sty     length
    beq     @loop                   ; Always
@end:
    rts
.endproc

;----------------------------------------------------------------------
; Build the absolute destination directory in path and base
; Out: C=0 Ok, C=1 path too long
;----------------------------------------------------------------------
.proc build_base
    ldy     #$00
    sty     length

    ; tar_destdir is ptr1
    lda     tar_destdir
    ora     tar_destdir+1
    beq     @cwd
    lda     (tar_destdir),y
    beq     @cwd
    cmp     #'/'
    beq     @dest                   ; Absolute

    ; Relative : cwd + '/' + destdir
    lda     tar_destdir
    pha
    lda     tar_destdir+1
    pha
    jsr     append_cwd
    bcs     @slash_done
    jsr     append_slash
@slash_done:
    pla
    sta     ptr1+1
    pla
    sta     ptr1
    bcs     @error

@dest:
    jsr     append
    jmp     @done
@cwd:
    jsr     append_cwd
@done:
    bcs     @error
    jsr     strip_slash
    lda     #M_BASE
    jsr     copy_path
    clc
@error:
    rts

append_cwd:
    getcwd  ptr1
    jmp     append
.endproc

;----------------------------------------------------------------------
; Build the absolute path of the entry : base + '/' + name
; Leading "./" and '/' of the name are removed, trailing '/' too.
; Out: C=0 Ok, Z=1 if the name is empty
;      C=1 path too long
;----------------------------------------------------------------------
.proc build_path
    start   := opos                 ; Not used yet

    ; path = base
    lda     #M_BASE
    jsr     point
    lda     #$00
    sta     length
    jsr     append
    jsr     append_slash
    bcs     @error
    lda     length
    sta     start                   ; Length before the name

    ; Skip leading "./" and "/"
    lda     buf
    sta     ptr1
    lda     buf+1
    sta     ptr1+1
@skip:
    ldy     #$00
    lda     (ptr1),y
    cmp     #'/'
    beq     @skip_one
    cmp     #'.'
    bne     @name
    iny
    lda     (ptr1),y
    beq     @skip_one               ; "." alone is skipped too
    cmp     #'/'
    bne     @name                   ; ".xxx" is a name
    jsr     next_char
@skip_one:
    jsr     next_char
    jmp     @skip

@name:
    jsr     append
    bcs     @error
    jsr     strip_slash

    ; Nothing after the base (or the '/' was removed) ?
    lda     start
    cmp     length
    lda     #$00
    bcs     @empty                  ; start >= length
    lda     #$01
@empty:
    clc
    tax                             ; Z
@error:
    rts
.endproc
