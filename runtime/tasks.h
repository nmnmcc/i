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
    Processor *on;        // while it runs
    uint64_t poll, place; // the last call of 'poll' that watches its descriptors, and where they are
};

#define i_current (i_here()->processor->task)

// The running function asks the scheduler soon whether to go on.
static inline void i_ask(void) { I_STORE(i_here()->processor->asked, 1); }

// One processor at a time has the lock of the scheduler. Everything here needs it, and so does C code that tasks use
// together. 'i_lock' can be called again by what has the lock. A task that waits gives the lock up, and has it again when it
// goes on. So for what has the lock, nothing changes between two waits. Call i code without it, unless the call is short:
// 'I_FREELY(i_apply0(f, s))'. What 'i_start_task' runs starts and ends with the lock.
void i_lock(void);
void i_unlock(void);
int i_let_go(void); // gives the lock up, and returns what 'i_take_back' needs
void i_take_back(int held);
void i_give_way(void); // lets the processors that wait for the lock have it first. For a long calculation in C.

#define I_FREELY(call)                                                                                                 \
    ({                                                                                                                 \
        int held_ = i_let_go();                                                                                        \
        I result_ = (call);                                                                                            \
        i_take_back(held_);                                                                                            \
        result_;                                                                                                       \
    })

// Has the lock until the block ends.
static inline void i_unlock_at_end(int *held) { i_unlock(); }

#define I_LOCKED                                                                                                       \
    __attribute__((cleanup(i_unlock_at_end), unused)) int locked_ = 0;                                                 \
    i_lock()

I i_read(Cell *cell);
void i_write(Cell *cell, I value); // takes the value
uint64_t i_world(void);
int64_t i_ticks(void); // in milliseconds
int64_t i_nanoseconds(void);
int i_pipe(int ends[2]);
World *i_enter_clock(void);
void i_leave_clock(World *previous);
bool i_wait(Waiters *list, uint64_t world);

// A task that waits to give or to get a value. It is on the stack of its task, and in the list until the task goes on, or
// until another one has exchanged the value with it. So the task does not need its turn to have the value at once.
typedef struct Waiter {
    Task *task;
    struct Waiter *previous, *next;
    I item;
    bool served;
} Waiter;

bool i_wait_to_exchange(Waiters *list, uint64_t world, Waiter *waiter); // false only if nothing has been exchanged
Waiter *i_partner(Waiters *list);            // the next one, if it can be served in its place
void i_serve(Waiters *list, Waiter *waiter); // after the exchange
void i_wake_first(Waiters *list);
void i_notify(Waiters *list, bool all);
void i_start_task(Task *task, void (*run)(void *), void *argument);
void i_cancel(Task *task);
void i_break(Task *task); // leaves what the task does, until its scope has ended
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
