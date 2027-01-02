// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#ifndef I_TASKS_H
#define I_TASKS_H
#include "native.h"
#include <poll.h>

typedef struct Task Task;
typedef struct World World;

struct Task {
    void (*run)(void *);
    void *argument;
    Fiber *stack;
    I hold, choice, context;
    Task *next, **previous;
    bool running, finished, cancelled, deadlock;
    int shield, broken;
    World *world;
    bool internal;
    size_t timer;
    Cell *clock;
    struct pollfd *fds;
    nfds_t count;
    unsigned budget;
};

#define i_current (i_here()->processor->task)

// The running function asks the scheduler soon whether to go on.
static inline void i_ask(void) { I_STORE(i_here()->processor->asked, 1); }

uint64_t i_world(void);
int64_t i_ticks(void);
int i_pipe(int ends[2]);
World *i_enter_clock(void);
void i_leave_clock(World *previous);
bool i_wait(Waiters *list, uint64_t world);
void i_wake_first(Waiters *list);
void i_notify(Waiters *list, bool all);
void i_start_task(Task *task, void (*run)(void *), void *argument);
void i_cancel(Task *task);
void i_wake(Task *task);
bool i_park(void);
bool i_continue(void);
bool i_poll(struct pollfd *fds, nfds_t count, int timeout);
bool i_idle(struct pollfd *fd, int timeout);
I i_delay(int64_t milliseconds, Cell *clock);

static inline Leaving i_leave(void) {
    Leaving reason = i_leaving;
    i_leaving = (Leaving) {0};
    return reason;
}

void i_merge(Leaving *before, Leaving after);
I i_conclude(I result, Leaving reason);

static inline I i_pair(I a, I b) {
    I pair = i_set(i_shape(0, NULL, 2, 0, NULL));
    I_FIELD(pair, 0) = a;
    I_FIELD(pair, 1) = b;
    return pair;
}
#endif
