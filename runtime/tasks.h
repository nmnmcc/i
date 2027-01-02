// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#ifndef I_TASKS_H
#define I_TASKS_H
#include "native.h"
#include <poll.h>
#include <pthread.h>

typedef struct Task Task;
typedef struct World World;

// How many tasks have not ended yet. The last one wakes the owner. The others only count, so they need no lock.
typedef struct {
    struct Lock *lock; // that of the owner
    int64_t left;
    Task *owner;
} Countdown;

struct Task {
    void (*run)(void *);
    void *argument;
    Fiber *stack;
    I hold, choice, context;
    Countdown *countdown; // or NULL
    Task *next;
    int state; // see scheduler.c
    bool finished, cancelled, deadlock, internal, outside;
    int shield, broken;
    World *world;
    size_t timer;
    Cell *clock;
    Processor *on; // while it runs
    Held held;     // the lock that it has when it goes on
    // A task that has waited is in a list of the processor where it first did, whose number is 'home' less one. 'since' is
    // when it began to wait the last time.
    int home;
    Task *older, *newer;
    uint64_t since;
};

#define i_current (i_here()->processor->task)

// The running function asks the scheduler soon whether to go on.
static inline void i_ask(void) { I_STORE(i_here()->processor->asked, 1); }

// Everything that tasks use together has a lock. 'I_LOCKED' takes the one of all that has no lock of its own, and
// 'I_HOLDS(&queue->lock)' another one, until the block ends. What has a lock can take it again. A task that waits gives its
// lock up, and has it again when it goes on. So for what has the lock, nothing changes between two waits. Call i code without
// it, unless the call is short: 'I_FREELY(i_apply0(f, s))'. A task starts and ends with the lock of the one that starts it.
typedef struct Lock {
    int state;      // see locks.c
    int queued;     // how many threads wait for it
    unsigned turns; // how many of them have got it
} Lock;

extern Lock i_common;

void i_hold(Lock *lock);
void i_let(void);
Held i_let_go(void); // gives the lock up, and returns what 'i_take_back' needs
void i_take_back(Held held);
void i_give_way(void); // lets the processors that wait for the lock have it first. For a long calculation in C.

static inline void i_lock(void) { i_hold(&i_common); }

static inline void i_unlock(void) { i_let(); }

#define I_FREELY(call)                                                                                                 \
    ({                                                                                                                 \
        Held held_ = i_let_go();                                                                                       \
        I result_ = (call);                                                                                            \
        i_take_back(held_);                                                                                            \
        result_;                                                                                                       \
    })

static inline void i_let_at_end(int *unused) { i_let(); }

#define I_HOLDS(lock)                                                                                                  \
    __attribute__((cleanup(i_let_at_end), unused)) int holds_ = 0;                                                     \
    i_hold(lock)
#define I_LOCKED I_HOLDS(&i_common)

// For the scheduler: a lock for a few steps that touch no i value and do not wait.
enum { I_FREE, I_TAKEN, I_AWAITED };

__attribute__((noinline, cold)) void i_seize_slowly(Lock *lock);
__attribute__((noinline, cold)) void i_call_waiting(Lock *lock);

static inline bool i_try(Lock *lock) {
    int state = I_FREE;
    return __atomic_compare_exchange_n(&lock->state, &state, I_TAKEN, false, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED);
}

static inline void i_seize(Lock *lock) {
    if (i_several && !i_try(lock)) i_seize_slowly(lock);
}

static inline void i_free(Lock *lock) {
    if (i_several && __atomic_exchange_n(&lock->state, I_FREE, __ATOMIC_RELEASE) == I_AWAITED) i_call_waiting(lock);
}

Held i_take_down(Processor *p); // forgets the lock without giving it up
extern int i_started;           // how many processors there are
void i_be_calm(void);
void i_be_active(void);
void i_make_way(void); // for a processor that wants the others to be calm
void i_ask_all(void);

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
void i_start_task(Task *task, void (*run)(void *), void *argument, Countdown *countdown);
void i_cancel(Task *task);
void i_break(Task *task); // leaves what the task does, until its scope has ended
void i_mend(Task *task);  // when it has
bool i_wake(Task *task);  // false if it does not wait
bool i_park(void);
bool i_continue(void);
bool i_poll(struct pollfd *fds, nfds_t count, int timeout);
// For a descriptor that is only waited for after the system had nothing to read from it, or no room to write to it. The
// system then needs to hear of it just once. Ends before the descriptor is closed.
void i_keep_watch(int fd);
void i_end_watch(int fd);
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
