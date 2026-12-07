/* libcsvx: tiny CSV field helpers shared by the finance tools. */
struct csvx_field { char *text; int len; };
int csvx_split(char *line, struct csvx_field *out, int max);
int csvx_trim_field(struct csvx_field *f);
