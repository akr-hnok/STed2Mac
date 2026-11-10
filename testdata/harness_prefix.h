/*  Harness-only: replicate the app's strcpy-overlap workaround  */
#include <string.h>
#define strcpy(dst, src) memmove((dst), (src), strlen(src) + 1)
