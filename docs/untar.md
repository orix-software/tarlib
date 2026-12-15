# Function: untar

### Extract a tar archive (tarlib)

## SYNOPSYS
+ #include <tarlib.h>
+ unsigned char untar(const char *tarfile, const char *destdir, unsigned char flags);

## EXAMPLES
+ ret = untar("/home/test.tar", "/usr/share/test", TAR_VERBOSE);
+ ret = untar("test.tar", NULL, 0);

## DESCRIPTION
**untar** extracts the files and directories of **tarfile** into **destdir**.
**destdir** is created if it does not exist. NULL or "" means the current directory.
Existing files are kept (skipped) unless TAR_OVERWRITE is set. An existing empty file is handled like a missing one.
ustar (POSIX) and GNU archives are accepted. Leading "./" and "/" in names are removed.

## OPTIONS
*  TAR_OVERWRITE ^Breplace existing files
*  TAR_VERBOSE ^Bprint the path of each entry

## RETURN
*  0 TAR_OK ^Bextracted
*  1 TAR_ERR_OPEN ^Bcan not open the archive
*  2 TAR_ERR_FORMAT ^Bnot a tar archive
*  3 TAR_ERR_PATH ^Bpath too long (48 chars max)
*  4 TAR_ERR_MKDIR ^Bcan not create a directory
*  5 TAR_ERR_CREATE ^Bcan not create a file
*  6 TAR_ERR_WRITE ^Bwrite error
*  7 TAR_ERR_READ ^Btruncated archive
*  8 TAR_WARN_EXISTS ^Bexisting files skipped

## SOURCE
https://github.com/orix-software/tarlib
