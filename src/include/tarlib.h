#ifndef TARLIB_H
#define TARLIB_H

/*
 * tarlib : extract a .tar archive (ustar / GNU tar) on Orix
 *
 * Link with tarlib.lib.
 */

/* Flags for untar() */
#define TAR_OVERWRITE   0x01 /* Replace existing files (default : keep them and skip) */
#define TAR_VERBOSE     0x02 /* Print the path of each extracted entry */

/* Return codes of untar() */
#define TAR_OK          0    /* Archive extracted */
#define TAR_ERR_OPEN    1    /* Can not open (or reopen) the archive */
#define TAR_ERR_FORMAT  2    /* Not a ustar archive */
#define TAR_ERR_PATH    3    /* Destination path too long (max 48 chars) */
#define TAR_ERR_MKDIR   4    /* Can not create a directory */
#define TAR_ERR_CREATE  5    /* Can not create a file */
#define TAR_ERR_WRITE   6    /* Write error (disk full ?) */
#define TAR_ERR_READ    7    /* Truncated archive or seek error */
#define TAR_WARN_EXISTS 8    /* Extracted, but some existing files were skipped (no TAR_OVERWRITE) */
#define TAR_ERR_MEMORY  9    /* Out of memory */

/*
 * Extract the archive 'tarfile' into the directory 'destdir'.
 *
 * tarfile : path of the .tar file (absolute or relative to the current directory)
 * destdir : destination directory (absolute or relative). Created if missing.
 *           NULL or "" : current directory.
 * flags   : TAR_OVERWRITE | TAR_VERBOSE, or 0
 *
 * Returns TAR_OK or an error code (see above).
 *
 * Limits : regular files ('0') and directories ('5') only, other entries are skipped.
 *          Full destination path <= 48 chars, names in 8.3 format (CH376).
 *          An existing empty file is handled like a missing one.
 *          Dates and permissions are not kept.
 */
unsigned char __fastcall__ untar(const char *tarfile, const char *destdir, unsigned char flags);

#endif
