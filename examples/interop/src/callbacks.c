// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"

// A callback takes the argument and one reference to its services.
I sample_call(I fn, I value, Services *services) { return i_apply1(fn, value, i_keep_services(services)); }

I sample_twice(I fn, I value, Services *services) {
    I first = sample_call(i_keep(fn), value, services);
    if (!first) {
        i_drop(fn);
        return 0;
    }
    return sample_call(fn, first, services);
}

I sample_repeat(I count, I action, Services *services) {
    int64_t end = i_to_int(count);
    i_drop(count);
    for (int64_t i = 0; i < end; i++) {
        I unit = sample_call(i_keep(action), i_int(i), services);
        if (!unit) {
            i_drop(action);
            return 0;
        }
        i_drop(unit);
    }
    i_drop(action);
    return i_unit;
}
