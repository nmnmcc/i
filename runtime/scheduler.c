// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

// The queue owns no task. A call that starts a task keeps it until it has ended.
// In particular, a task that waits on a clock needs no separate timer allocation.
Task *i_current;
static Task *ready, **last = &ready, *waiting;
static Task *root;

// Each virtual clock counts the tasks that can still make progress. A nested
// clock, a real timer, I/O, or a wait on an outside queue keeps the count up.
// Unrelated tasks (in particular the test runner) have no say in this clock.
struct World {
    uint64_t id;
    size_t tasks, active;
};

uint64_t i_world(void) { return i_current->world ? i_current->world->id : 0; }

World *i_enter_clock(void) {
    static uint64_t serial;
    World *previous = i_current->world;
    World *world = malloc(sizeof *world);
    if (!world) abort();
    *world = (World) {++serial, 1, 1};
    i_current->world = world;
    return previous;
}

static void pause_world(World *world) {
    if (--world->active) return;
    Task *first = NULL, *blocked = NULL;
    for (Task *t = waiting; t; t = t->next) {
        if (t->world != world) continue;
        if (t->clock && (!first || t->wake <= first->wake)) first = t;
        if (!blocked && !t->fds) blocked = t;
    }
    if (first) {
        // Wake just one. It may cancel the next sleeper, even at the same time.
        Cell *clock = first->clock;
        i_drop(clock->value);
        clock->value = i_int(first->wake);
        i_wake(first);
    } else if (blocked) {
        blocked->deadlock = true;
        i_wake(blocked);
    }
}

void i_leave_clock(World *previous) {
    World *world = i_current->world;
    i_current->world = previous;
    if (!world) return;
    if (!--world->tasks)
        free(world);
    else
        pause_world(world);
}

static int timers;
static nfds_t watching;
// The system can deliver the signal to a thread doing a lookup in C.
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "Signal notification requires lock-free integers.");
_Atomic int i_asked;
static atomic_int interrupted, first_signal;
static int signal_input = -1;
static atomic_int signal_output = -1;

// Keep internal descriptors out of the slots of closed standard streams
// and out of the programs that a command starts.
int i_pipe(int ends[2]) {
    int pair[2];
    if (pipe(pair)) return -1;
    for (int i = 0; i < 2; i++) {
        int fd = pair[i];
        int result = fd < 3 ? fcntl(fd, F_DUPFD_CLOEXEC, 3) : fcntl(fd, F_SETFD, FD_CLOEXEC);
        if (result < 0) {
            int saved = errno;
            close(pair[0]);
            close(pair[1]);
            errno = saved;
            return -1;
        }
        if (fd < 3) {
            close(fd);
            pair[i] = result;
        }
    }
    ends[0] = pair[0];
    ends[1] = pair[1];
    return 0;
}

// A signal can arrive after the check of interrupted but before poll.
// Only a program that blocks needs the pipe.
static int signal_pipe(void) {
    if (signal_input >= 0) return signal_input;
    int pair[2];
    if (i_pipe(pair)) return -1;
    if (fcntl(pair[1], F_SETFL, O_NONBLOCK) < 0) {
        close(pair[0]);
        close(pair[1]);
        return -1;
    }
    signal_output = pair[1];
    signal_input = pair[0];
    return signal_input;
}

static void interrupt(int signal) {
    // Let the first request run cleanups. A second one also stops a cleanup
    // that never completes. _Exit is safe in a signal handler.
    if (atomic_exchange(&first_signal, signal)) _Exit(128 + signal);
    interrupted = signal;
    i_asked = 1;
    int fd = signal_output;
    if (fd >= 0) {
        int saved = errno;
        ssize_t sent = write(fd, "", 1);
        (void) sent;
        errno = saved;
    }
}

int64_t i_ticks(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) abort();
    return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static void enqueue(Task *task) {
    task->next = NULL;
    *last = task;
    last = &task->next;
    task->running = true;
    i_asked = 1;
}

void i_start_task(Task *task, void (*run)(void *), void *argument) {
    *task = (Task) {.run = run, .argument = argument, .context = i_context()};
    if (i_current && i_current->world) {
        task->world = i_current->world;
        task->world->tasks++;
        task->world->active++;
    }
    enqueue(task);
}

void i_wake(Task *task) {
    if (task->running || task->finished) return;
    if (task->wake && !task->clock) --timers;
    watching -= task->count;
    if (task->internal) task->world->active++;
    task->internal = false;
    *task->previous = task->next;
    if (task->next) task->next->previous = task->previous;
    // Finish a cancelled wait before the next arrival. In a race for a
    // resource this lets the winner finish cancelling its timer first.
    if (task->cancelled && !task->shield && ready) {
        task->next = ready;
        ready = task;
        task->running = true;
        i_asked = 1;
    } else
        enqueue(task);
}

void i_cancel(Task *task) {
    task->cancelled = true;
    if (!task->shield) i_wake(task);
    i_asked = 1;
}

bool i_continue(void) {
    if (i_current->deadlock) {
        i_current->deadlock = false;
        i_panic("Every task waits for another one, so none of them can go on.");
        // A cleanup that also waits forever is part of the same deadlock.
        i_leaving.target = 0;
        return false;
    }
    if ((i_current->cancelled || i_current->broken) && !i_current->shield) {
        i_leaving = (Leaving) {.why = I_CANCELLED};
        return false;
    }
    return true;
}

bool i_answer(void) {
    if (interrupted) {
        interrupted = 0;
        i_cancel(root);
    }
    if (!i_continue()) return false;
    if (--i_current->budget) return true;
    enqueue(i_current);
    i_suspend();
    return i_continue();
}

static bool park(bool internal) {
    if (!i_continue()) return false;
    Task *task = i_current;
    task->running = false;
    watching += task->count;
    task->previous = &waiting;
    task->next = waiting;
    if (waiting) waiting->previous = &task->next;
    waiting = task;
    if (task->wake && !task->clock) ++timers;
    task->internal = internal && task->world;
    if (task->internal) pause_world(task->world);
    i_suspend();
    return i_continue();
}

bool i_park(void) { return park(true); }

I i_delay(int64_t ms, Cell *clock) {
    if (ms <= 0) return i_unit;
    int64_t time = clock ? i_to_int(clock->value) : i_ticks();
    int64_t deadline;
    if (__builtin_add_overflow(time, ms, &deadline)) return i_panic("The time to wake is out of range.");
    Task *task = i_current;
    task->clock = clock;
    task->wake = deadline;
    bool ok = park(clock != NULL);
    task->clock = NULL;
    task->wake = 0;
    return ok ? i_unit : 0;
}

// A blocked call keeps its own descriptors on its stack until it resumes.
// The scheduler waits for all of them at once, together with the nearest timer.
static bool watch(struct pollfd *fds, nfds_t count, int timeout, bool idle) {
    Task *task = i_current;
    for (nfds_t i = 0; i < count; i++) fds[i].revents = 0;
    task->fds = fds;
    task->count = count;
    task->wake = timeout < 0 ? 0 : i_ticks() + timeout;
    bool done = park(idle);
    task->wake = 0;
    task->fds = NULL;
    task->count = 0;
    return done;
}

bool i_poll(struct pollfd *fds, nfds_t count, int timeout) { return watch(fds, count, timeout, false); }

// A server listening for the next request has no work in progress. It must
// not hold back a virtual clock between two requests.
bool i_idle(struct pollfd *fd, int timeout) { return watch(fd, 1, timeout, true); }

static void events(int64_t remaining) {
    int wake = ready ? -1 : signal_pipe();
    if (interrupted) return;
    struct pollfd local[32];
    nfds_t count = watching + (wake >= 0);
    struct pollfd *fds = count <= 32 ? local : malloc(count * sizeof *fds);
    if (!fds) abort();
    nfds_t n = 0;
    int timeout = remaining > INT32_MAX ? INT32_MAX : (int) remaining;
    if (ready)
        timeout = 0;
    else if (wake < 0 && timeout > 50)
        timeout = 50; // Check signals even when the process has run out of descriptors.
    for (Task *t = waiting; t; t = t->next) {
        for (nfds_t i = 0; i < t->count; i++) fds[n++] = t->fds[i];
    }
    if (wake >= 0) fds[n++] = (struct pollfd) {.fd = wake, .events = POLLIN};
    int result = poll(fds, n, timeout);
    if (result < 0 && errno != EINTR) {
        perror("i: poll");
        abort();
    }
    if (result > 0) {
        if (wake >= 0 && (fds[n - 1].revents & POLLIN)) {
            char byte;
            ssize_t received = read(wake, &byte, 1);
            (void) received;
        }
        n = 0;
        for (Task *t = waiting, *next; t; t = next) {
            next = t->next;
            bool awake = false;
            for (nfds_t i = 0; i < t->count; i++) {
                t->fds[i].revents = fds[n++].revents;
                if (t->fds[i].revents) awake = true;
            }
            if (awake) i_wake(t);
        }
    }
    if (fds != local) free(fds);
}

static int64_t expire(void) {
    // A late wakeup can leave several timers overdue. Take the earliest
    // first. The oldest wait is last in the list, so it wins a tie.
    Task *first = NULL;
    for (Task *t = waiting; t; t = t->next)
        if (!t->clock && t->wake && (!first || t->wake <= first->wake)) first = t;
    if (!first) return INT64_MAX;
    int64_t remaining = first->wake - i_ticks();
    if (remaining > 0) return remaining;
    i_wake(first);
    return 0;
}

static void serve(Task *task) {
    i_current = task;
    task->budget = 1024;
    i_asked = ready || timers || watching || task->cancelled || task->broken;
    if (interrupted) i_asked = 1;
    if (!task->stack) {
        task->stack = i_fiber(task->run, task->argument, i_move(&task->context));
        if (!task->stack) {
            fputs("i: Cannot reserve a task stack.\n", stderr);
            abort();
        }
    }
    if (i_resume(task->stack)) {
        i_leave_clock(NULL);
        task->finished = true;
        task->running = false;
        i_free_fiber(task->stack);
        task->stack = NULL;
        if (task->hold) i_drop(task->hold);
    }
    i_current = NULL;
}

typedef struct {
    I (*start)(void);
    I result;
} Program;

static void program(void *argument) {
    Program *p = argument;
    p->result = p->start();
}

I i_main_task(I (*start)(void)) {
    Program p = {start, 0};
    Task task;
    root = &task;
    i_start_task(root, program, &p);
    struct sigaction action = {.sa_handler = interrupt}, old_int, old_term;
    sigemptyset(&action.sa_mask);
    void (*old_pipe)(int) = signal(SIGPIPE, SIG_IGN);
    sigaction(SIGINT, &action, &old_int);
    sigaction(SIGTERM, &action, &old_term);
    while (!task.finished) {
        if (interrupted) {
            interrupted = 0;
            i_cancel(root);
        }
        int64_t remaining = timers ? expire() : INT64_MAX;
        if (watching || (!ready && timers)) {
            events(remaining);
            if (!ready) continue;
        }
        if (ready) {
            Task *next = ready;
            ready = next->next;
            if (!ready) last = &ready;
            serve(next);
        } else {
            if (!waiting) abort();
            waiting->deadlock = true;
            i_wake(waiting);
        }
    }
    signal(SIGPIPE, old_pipe);
    sigaction(SIGINT, &old_int, NULL);
    sigaction(SIGTERM, &old_term, NULL);
    if (signal_input >= 0) {
        close(signal_output);
        close(signal_input);
        signal_output = signal_input = -1;
    }
    root = NULL;
    if (!p.result && first_signal && i_leaving.why == I_CANCELLED) {
        i_leaving = (Leaving) {0};
        return i_int(128 + first_signal);
    }
    return p.result;
}

bool i_testing;

// A waiter stays on the stack of its task. Cancellation unlinks it before it returns.
typedef struct Waiter {
    Task *task;
    struct Waiter *previous, *next;
} Waiter;

bool i_wait(Waiters *list, uint64_t world) {
    Waiter waiter = {i_current, list->tail, NULL};
    if (list->tail)
        list->tail->next = &waiter;
    else
        list->head = &waiter;
    list->tail = &waiter;
    bool ok = park(i_world() == world);
    if (waiter.next)
        waiter.next->previous = waiter.previous;
    else
        list->tail = waiter.previous;
    if (waiter.previous)
        waiter.previous->next = waiter.next;
    else
        list->head = waiter.next;
    return ok;
}

void i_wake_first(Waiters *list) {
    if (list->head) i_wake(list->head->task);
}

void i_notify(Waiters *list, bool all) {
    for (Waiter *w = list->head; w; w = w->next) {
        if (w->task->running) continue;
        i_wake(w->task);
        if (!all) break;
    }
}
