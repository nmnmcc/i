// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <math.h>

double number_hypotenuse(double x, double y) { return hypot(x, y); }

int64_t number_halved(int64_t n) {
    if (n % 2 == 0) return n / 2;
    return (int64_t) i_panic("%lld is odd.", (long long) n);
}

bool number_both(bool a, bool b) {
    if (a != b) i_panic("The two differ.");
    return a && b;
}

int64_t number_size(I items, int64_t unit) { return ((Array *) items)->length * unit; }

int64_t number_lost(void) { return I_LOST; }

I number_stored(I value, Services *s) {
    double x = i_use_float(value);
    I pair = i_set(i_shape(0, NULL, 2, 0, NULL));
    I_FIELD(pair, 0) = i_float(x);
    I_FIELD(pair, 1) = i_float(-x);
    return pair;
}
