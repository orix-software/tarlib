/* Test of tarlib : untartest <archive.tar> [destdir|-] [o] */
#include <stdio.h>
#include <string.h>
#include "tarlib.h"

int main(int argc, char *argv[])
{
    unsigned char ret;
    unsigned char flags = TAR_VERBOSE;
    const char *dest = NULL;

    if (argc < 2) {
        printf("usage: untartest file.tar [dir] [o]\n");
        return 1;
    }

    if (argc > 2 && strcmp(argv[2], "-") != 0)
        dest = argv[2];

    if (argc > 3 && argv[3][0] == 'o')
        flags |= TAR_OVERWRITE;

    ret = untar(argv[1], dest, flags);
    printf("untar returns %d\n", ret);
    return ret;
}
