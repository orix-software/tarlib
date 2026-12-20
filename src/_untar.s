;----------------------------------------------------------------------
; tarlib : C entry point
; unsigned char __fastcall__ untar(const char *tarfile, const char *destdir, unsigned char flags);
;----------------------------------------------------------------------

.include "zeropage.inc"

.import popax

.include "tarlib.inc"

.export _untar

.proc _untar
    pha                             ; flags
    jsr     popax                   ; destdir
    pha
    txa
    pha
    jsr     popax                   ; tarfile
    sta     tar_archive
    stx     tar_archive+1
    pla
    sta     tar_destdir+1
    pla
    sta     tar_destdir
    pla
    jmp     tar_extract
.endproc
