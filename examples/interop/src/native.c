// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <math.h>
#include <stdlib.h>

double sample_root(double x) { return sqrt(x); }

int64_t sample_greater(int64_t a, int64_t b) { return a > b ? a : b; }

double sample_pi(void) { return acos(-1); }

// The last reference to the handle releases its storage, including the last string.
static void release(void *pointer) {
    I *text = pointer;
    i_drop(*text);
    free(text);
}

I sample_buffer(Services *services) {
    I *text = malloc(sizeof *text);
    if (!text) return i_panic("Cannot allocate the buffer.");
    *text = i_text("");
    return i_host(text, release);
}

I sample_append(I builder, I part, Services *services) {
    I *text = ((Host *) builder)->pointer;
    *text = i_p_concat(*text, part, services);
    return builder;
}

I sample_contents(I builder, Services *services) {
    I *text = ((Host *) builder)->pointer;
    I result = i_keep(*text);
    i_drop(builder);
    return result;
}
