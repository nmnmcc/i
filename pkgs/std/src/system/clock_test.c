// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <time.h>

I clock_twice(I body, Services *s) {
    I a = i_apply1(i_keep(body), i_int(1), i_keep_services(s));
    if (!a) {
        i_drop(body);
        return 0;
    }
    I b = i_apply1(body, i_int(2), i_keep_services(s));
    if (!b) {
        i_drop(a);
        return 0;
    }
    return i_p_add(a, b, s);
}

I clock_work(Services *s) {
    struct timespec t = {0, 50000000};
    nanosleep(&t, NULL);
    return i_unit;
}
