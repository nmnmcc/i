// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <math.h>
#include <string.h>

I sample_area(I shape, Services *s) {
    bool circle = strcmp(((Set *) shape)->shape->name, "#Circle") == 0;
    double size = i_to_float(I_FIELD(shape, 0));
    i_drop(shape);
    return i_float(size * size * (circle ? acos(-1) : 1));
}

I sample_scaled(I shape, I factor, Services *s) {
    double size = i_to_float(I_FIELD(shape, 0));
    I result = i_set(((Set *) shape)->shape);
    I_FIELD(result, 0) = i_float(size * i_to_float(factor));
    i_drop(shape);
    i_drop(factor);
    return result;
}
