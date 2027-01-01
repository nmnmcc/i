// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <time.h>
#include <unistd.h>

static pthread_t worker;

static void *send_interrupt(void *unused) {
    struct timespec delay = {0, 50000000};
    nanosleep(&delay, NULL);
    // raise targets the calling thread. It cannot interrupt the scheduler's poll.
    raise(SIGINT);
    return NULL;
}

I test_interrupt(Services *s) {
    close(STDIN_FILENO);
    if (pthread_create(&worker, NULL, send_interrupt, NULL)) return i_panic("Cannot start the signal thread.");
    return i_unit;
}

I test_finish_interrupt(Services *s) {
    if (pthread_join(worker, NULL)) return i_panic("Cannot join the signal thread.");
    if (fcntl(STDIN_FILENO, F_GETFD) >= 0 || errno != EBADF) return i_panic("The scheduler reopened standard input.");
    return i_unit;
}
