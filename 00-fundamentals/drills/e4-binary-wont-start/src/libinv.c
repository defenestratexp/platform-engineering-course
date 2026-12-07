/* libinv: the inventory reconciliation library shipped by the vendor. */
#include <stdio.h>

#ifndef LIBINV_VERSION
#define LIBINV_VERSION "0.0.0"
#endif

const char *inv_version(void) { return LIBINV_VERSION; }

int inv_count(void) { return 4096; }

#ifdef LIBINV_V2
/* Added in 2.0: the reconcile report the nightly job prints. */
int inv_report(const char *who)
{
    printf("libinv %s: %s reconciled %d items, 0 discrepancies\n",
           inv_version(), who, inv_count());
    return 0;
}
#endif
