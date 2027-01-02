// SPDX-License-Identifier: GPL-3.0-or-later

#include <time.h>

#include "native.h"

int64_t speed_nanoseconds(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec * INT64_C(1000000000) + now.tv_nsec;
}
