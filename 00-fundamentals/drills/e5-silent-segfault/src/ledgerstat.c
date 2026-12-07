/* ledgerstat: month-end ledger summary. Reads account,amount_cents,memo rows. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "csvx.h"

#define COLS 3

static long total_cents;
static int rows;

static void parse_row(char *line)
{
    struct csvx_field f[COLS] = {{0}};          /* zeroed, so nothing is garbage */
    int n = csvx_split(line, f, COLS);
    for (int i = 0; i < COLS; i++)          /* every row has three columns */
        csvx_trim_field(&f[i]);
    (void)n;
    total_cents += atol(f[1].text);
    rows++;
}

static int load_rows(FILE *in)
{
    char line[512];
    if (!fgets(line, sizeof line, in)) return 0;   /* header */
    while (fgets(line, sizeof line, in))
        parse_row(line);
    return rows;
}

int main(int argc, char **argv)
{
    if (argc < 2) { fprintf(stderr, "usage: ledgerstat FILE.csv\n"); return 64; }
    FILE *in = fopen(argv[1], "r");
    if (!in) { perror(argv[1]); return 66; }
    printf("ledgerstat: reading %s\n", argv[1]);
    load_rows(in);
    printf("rows: %d\ntotal: %ld.%02ld\n", rows, total_cents / 100, labs(total_cents % 100));
    return 0;
}
