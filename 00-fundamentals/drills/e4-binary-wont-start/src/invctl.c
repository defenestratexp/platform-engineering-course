/* invctl: vendor CLI, release 2.1. */
#include <stdio.h>
#include <string.h>

const char *inv_version(void);
int inv_report(const char *who);

int main(int argc, char **argv)
{
    if (argc > 1 && strcmp(argv[1], "--version") == 0) {
        printf("invctl 2.1 (libinv %s)\n", inv_version());
        return 0;
    }
    if (argc > 1 && strcmp(argv[1], "reconcile") == 0)
        return inv_report("invctl");
    fprintf(stderr, "usage: invctl reconcile | --version\n");
    return 64;
}
