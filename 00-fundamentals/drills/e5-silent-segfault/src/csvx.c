#include <ctype.h>
#include <string.h>
#include "csvx.h"

/* Splits a line in place on commas. Fields past the last comma are left untouched. */
int csvx_split(char *line, struct csvx_field *out, int max)
{
    int n = 0;
    char *p = line;
    while (n < max) {
        char *c = strchr(p, ',');
        out[n].text = p;
        out[n].len = c ? (int)(c - p) : (int)strcspn(p, "\r\n");
        n++;
        if (!c) break;
        p = c + 1;
    }
    return n;
}

/* Strips leading and trailing blanks. Returns the new length. */
int csvx_trim_field(struct csvx_field *f)
{
    while (isspace((unsigned char)f->text[0]) && f->len > 0) { f->text++; f->len--; }
    while (f->len > 0 && isspace((unsigned char)f->text[f->len - 1])) f->len--;
    return f->len;
}
