// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <unistd.h>

static int computing, waiting;

// Comes back once as many calls are on their way as there should be, or after ten seconds.
static bool meet(int *here, int count) {
    __atomic_fetch_add(here, 1, __ATOMIC_RELAXED);
    for (int i = 0; i < 10000; i++) {
        if (__atomic_load_n(here, __ATOMIC_RELAXED) >= count) return true;
        usleep(1000);
    }
    return false;
}

I processors_compute(Services *s) { return i_bool(meet(&computing, 2)); }

I processors_wait(Services *s) { return i_bool(I_BLOCKING(meet(&waiting, 6))); }
