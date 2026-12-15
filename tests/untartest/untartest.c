/* Test of tarlib : untartest <archive.tar> [destdir|-] [o]
 *                  untartest unittest : all the unit tests (see tests/run.sub)
 */
#include <stdio.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include "tarlib.h"

static void create_file(const char *path)
{
    int fd = open(path, O_CREAT | O_WRONLY);

    if (fd != -1)
        close(fd);
}

static void check(const char *tar, const char *dest, unsigned char flags, unsigned char expected)
{
    unsigned char ret = untar(tar, dest, flags | TAR_VERBOSE);

    printf("%s %s returns %d\n", tar, dest, ret);
    if (ret != expected) {
        printf("KO, expected %d\n", expected);
        create_file("/badret");
    }
}

/* All the tests are done in one process : the kernel 2024.1 crashes, depending on the size of the
 * binary, when submit starts several programs (even an empty main()).
 * For the same reason /stopped is created here and not by run.sub.
 */
static int unit_tests(void)
{
    check("/test1.tar", "/out", 0, TAR_OK);
    check("/test2.tar", "/out", 0, TAR_WARN_EXISTS);
    check("/test1.tar", "/ovw", 0, TAR_OK);
    check("/test2.tar", "/ovw", TAR_OVERWRITE, TAR_OK);
    /* Relative to the current directory : /bin (see run.sub) */
    check("/test1.tar", "rel", 0, TAR_OK);
    check("/test3.tar", "/out", 0, TAR_OK);
    check("/nofile.tar", "/out", 0, TAR_ERR_OPEN);
    create_file("/stopped");
    return 0;
}

int main(int argc, char *argv[])
{
    unsigned char ret;
    unsigned char flags = TAR_VERBOSE;
    const char *dest = NULL;

    if (argc < 2) {
        printf("usage: untartest file.tar [dir] [o]\n");
        return 1;
    }

    if (strcmp(argv[1], "unittest") == 0)
        return unit_tests();

    if (argc > 2 && strcmp(argv[2], "-") != 0)
        dest = argv[2];

    if (argc > 3 && argv[3][0] == 'o')
        flags |= TAR_OVERWRITE;

    ret = untar(argv[1], dest, flags);
    printf("untar returns %d\n", ret);
    return ret;
}
