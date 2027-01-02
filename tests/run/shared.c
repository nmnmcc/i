// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"

I shared_value(I value, Services *s) {
    i_share(value);
    return value;
}

// Takes long enough for other processors to do the same meanwhile.
I shared_count(I value, Services *s) {
    for (int i = 0; i < 1000000; i++) i_drop(i_keep(value));
    return value;
}
