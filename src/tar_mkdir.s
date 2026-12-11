;----------------------------------------------------------------------
; tarlib : mkdir -p with the CH376
;
; Taken from untar (_mkdir in untar/src/utils/archive.s, Assinie).
; The kernel XMKDIR (SDK 'mkdir' macro) does not handle absolute paths
; nor several levels, that's why the CH376 is driven directly here.
; Tested with Orix v2025.X (Oricutron, 2026-12-10), cwd = "/" :
;   mkdir "/xa"       -> A=$2F, nothing created
;   mkdir "/xb/xc/xd" -> A=$2F, nothing created
;   mkdir "ra"        -> A=$14 (success), /RA created
;   mkdir "rb/rc/rd"  -> A=$42, nothing created
; Use the 'mkdir' macro here when XMKDIR handles these cases.
;
; /!\ No file must be open on the CH376 by the kernel when calling it
;     (the caller closes the archive before and reopens it after).
;----------------------------------------------------------------------

.include "telestrat.inc"
.include "zeropage.inc"

.export tar_mkdir_p

; CH376 commands and status (see orix-sdk/include/ch376.inc)
CH376_GET_STATUS        = $22
CH376_SET_FILENAME      = $2F
CH376_FILE_OPEN         = $32
CH376_FILE_CLOSE        = $36
CH376_DIR_CREATE        = $40
CH376_USB_INT_SUCCESS   = $14
CH376_ERR_OPEN_DIR      = $41

.segment "CODE"

;----------------------------------------------------------------------
; Create all the directories of an absolute path (like mkdir -p)
;
; In : AY = ptr to an absolute path ("/..."), null terminated, < 256 chars
; Out: C=0 Ok, C=1 error (a component exists as a file, no media...)
; Modify : A, X, Y, ptr1, tmp1
;----------------------------------------------------------------------
.proc tar_mkdir_p
    sta     ptr1
    sty     ptr1+1

    ; Open the root directory
    lda     #CH376_SET_FILENAME
    sta     CH376_COMMAND
    lda     #'/'
    sta     CH376_DATA
    lda     #$00
    sta     CH376_DATA

    lda     #CH376_FILE_OPEN
    sta     CH376_COMMAND
    jsr     wait_response
    cmp     #CH376_ERR_OPEN_DIR
    bne     error

    ldy     #$00
    lda     (ptr1),y
    cmp     #'/'
    bne     error                   ; Relative path : not supported

next_component:
    iny
    beq     error                   ; Path too long
    lda     (ptr1),y
    beq     ok                      ; End of path (or trailing '/')
    cmp     #'/'
    beq     next_component          ; Skip '//'

    ldx     #CH376_SET_FILENAME
    stx     CH376_COMMAND

@send_name:
    ; Upper case (CH376 short names)
    cmp     #'a'
    bcc     @send
    cmp     #'z'+1
    bcs     @send
    sbc     #$1F                    ; C=0 here : - $20
@send:
    sta     CH376_DATA
    iny
    beq     error
    lda     (ptr1),y
    beq     @create
    cmp     #'/'
    bne     @send_name

@create:
    ; Create (or open if it exists) this component
    sty     tmp1
    lda     #$00
    sta     CH376_DATA
    lda     #CH376_DIR_CREATE
    sta     CH376_COMMAND
    jsr     wait_response
    ldy     tmp1
    cmp     #CH376_USB_INT_SUCCESS
    bne     error

    lda     (ptr1),y
    bne     next_component          ; It's a '/'

ok:
    jsr     close
    clc
    rts

error:
    jsr     close
    sec
    rts

close:
    lda     #CH376_FILE_CLOSE
    sta     CH376_COMMAND
    lda     #$00                    ; Don't update the size
    sta     CH376_DATA
    ; Fall through
.endproc

;----------------------------------------------------------------------
; Wait the end of a CH376 command and return its status in A
; Modify : A, X, Y
;----------------------------------------------------------------------
.proc wait_response
    ldy     #$FF
@loop1:
    ldx     #$FF
@loop2:
    lda     CH376_COMMAND
    bmi     @wait

    lda     #CH376_GET_STATUS
    sta     CH376_COMMAND
    lda     CH376_DATA
    rts

@wait:
    dex
    bne     @loop2
    dey
    bne     @loop1
    lda     #$FF                    ; Timeout
    rts
.endproc
