;----------------------------------------------------------------------
; tarlib : extract a .tar archive (ustar / GNU tar) on Orix
;
; Assembly usage:
;       lda     #<archive_name
;       sta     tar_archive
;       lda     #>archive_name
;       sta     tar_archive+1
;       lda     #<dest_dir          ; or $0000 for the current directory
;       sta     tar_destdir
;       lda     #>dest_dir
;       sta     tar_destdir+1
;       lda     #TAR_VERBOSE        ; flags
;       jsr     tar_extract
;       ; A = TAR_OK or error code, Z=1 if TAR_OK
;----------------------------------------------------------------------

.ifndef TARLIB_INC
TARLIB_INC = 1

; The library can be in a ROM. It allocates 660 bytes (XMALLOC) and frees them.
; Modify : sreg, regsave, ptr1-4 and tmp1-4 of cc65. c_sp and regbank are kept.

.ifndef TARLIB_INTERNAL
    .import tar_extract
.endif

.globalzp ptr1, ptr2                ; cc65
tar_archive     := ptr2
tar_destdir     := ptr1

; Flags
TAR_OVERWRITE   = $01   ; Replace existing files (default : keep them and skip)
TAR_VERBOSE     = $02   ; Print the path of each extracted entry

; Return codes
TAR_OK          = 0     ; Archive extracted
TAR_ERR_OPEN    = 1     ; Can not open (or reopen) the archive
TAR_ERR_FORMAT  = 2     ; Not a ustar archive
TAR_ERR_PATH    = 3     ; Destination path too long (max 48 chars)
TAR_ERR_MKDIR   = 4     ; Can not create a directory
TAR_ERR_CREATE  = 5     ; Can not create a file
TAR_ERR_WRITE   = 6     ; Write error (disk full ?)
TAR_ERR_READ    = 7     ; Truncated archive or seek error
TAR_WARN_EXISTS = 8     ; Extracted, but some existing files were skipped
TAR_ERR_MEMORY  = 9     ; Out of memory

.endif
