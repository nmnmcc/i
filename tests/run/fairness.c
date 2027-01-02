// SPDX-License-Identifier: GPL-3.0-or-later
#include "tasks.h"

// Waiting on a gate yields the worker to other tasks.
static Waiters gate;
static bool opened, stopped;

I gate_pass(Services *s) {
    I_LOCKED;
    while (!opened)
        if (!i_wait(&gate, i_world())) return 0;
    return i_int(1);
}

I gate_open(Services *s) {
    I_LOCKED;
    opened = true;
    i_notify(&gate, true);
    return i_unit;
}

I gate_stopped(Services *s) {
    I_LOCKED;
    return i_int(stopped);
}

I gate_stop(Services *s) {
    I_LOCKED;
    stopped = true;
    return i_unit;
}

I gate_apply(I fn, I value, Services *s) { return i_apply1(fn, value, i_keep_services(s)); }
