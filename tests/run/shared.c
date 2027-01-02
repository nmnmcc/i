// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <pthread.h>

I shared_value(I value, Services *s) {
    i_share(value);
    return value;
}

static void *borrow(void *value) {
    for (int i = 0; i < 100000; i++) i_drop(i_keep((I) value));
    return NULL;
}

I shared_by_threads(I value, Services *s) {
    pthread_t threads[4];
    for (int i = 0; i < 4; i++)
        if (pthread_create(&threads[i], NULL, borrow, (void *) value)) return i_panic("Cannot start a thread.");
    for (int i = 0; i < 4; i++) pthread_join(threads[i], NULL);
    return value;
}
