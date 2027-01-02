// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "events.h"
#include "tasks.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#ifdef __APPLE__
int *i_errno(void) { return __error(); }
#else
int *i_errno(void) { return __errno_location(); }
#endif

// The queue owns no task. A call that starts a task keeps it until it has ended.
// In particular, a task that waits on a clock needs no separate timer allocation.
static Task *ready, **last = &ready, *waiting;
static Task *root;

// ---- The lock ----

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int limit = 1;   // how many processors there can be
static int started = 1; // how many there are
static int busy = 1;    // how many of them do not wait for the lock or for work
static bool stopping;   // whether one wants to be alone
static pthread_t threads[I_PROCESSORS];

void i_limit_processors(int n) { limit = n; }

// One stack can take the lock and another one of the same thread release it, which the sanitizer has to be told.
#if defined(__has_feature)
#if __has_feature(thread_sanitizer)
#include <sanitizer/tsan_interface.h>
#define TAKEN() __tsan_acquire(&busy)
#define RELEASED() __tsan_release(&busy)
#endif
#endif
#ifndef TAKEN
#define TAKEN() ((void) 0)
#define RELEASED() ((void) 0)
#endif

#if defined(__x86_64__)
#define PAUSE() __asm__ volatile("pause")
#elif defined(__aarch64__)
#define PAUSE() __asm__ volatile("isb")
#else
#define PAUSE() __asm__ volatile("")
#endif
enum { SPINS = 1024 };

static bool taken;     // whether a thread has the lock
static int queued;     // how many threads wait for the lock
static unsigned turns; // how many of them have got it

static void wait_for_lock(void) {
    __atomic_fetch_add(&queued, 1, __ATOMIC_RELAXED);
    pthread_mutex_lock(&lock);
    I_STORE(taken, true);
    __atomic_fetch_sub(&queued, 1, __ATOMIC_RELAXED);
    TAKEN();
    I_STORE(turns, turns + 1);
}

static bool try_lock(void) {
    if (I_LOAD(taken) || pthread_mutex_trylock(&lock)) return false;
    I_STORE(taken, true);
    TAKEN();
    return true;
}

static int64_t waited; // how many nanoseconds processors have waited for the lock since the last tick

// Most of what needs the lock takes less time than the system needs to let a thread wait.
static void seize(void) {
    if (try_lock()) return;
    int64_t start = i_nanoseconds();
    bool got = false;
    for (int i = 1; i <= SPINS && !got; i *= 2) {
        for (int k = 0; k < i; k++) PAUSE();
        got = try_lock();
    }
    if (!got) {
        __atomic_fetch_sub(&busy, 1, __ATOMIC_RELEASE);
        wait_for_lock();
        __atomic_fetch_add(&busy, 1, __ATOMIC_RELAXED);
    }
    waited += i_nanoseconds() - start;
}

static void release(void) {
    RELEASED();
    I_STORE(taken, false);
    pthread_mutex_unlock(&lock);
}

static void wait_on(pthread_cond_t *condition) {
    RELEASED();
    I_STORE(taken, false);
    pthread_cond_wait(condition, &lock);
    I_STORE(taken, true);
    TAKEN();
}

void i_lock(void) {
    Processor *p = i_here()->processor;
    if (!p->held++ && limit > 1) seize();
}

void i_unlock(void) {
    Processor *p = i_here()->processor;
    if (!--p->held && limit > 1) release();
}

int i_let_go(void) {
    Processor *p = i_here()->processor;
    int held = p->held;
    p->held = 0;
    if (held && limit > 1) release();
    return held;
}

void i_take_back(int held) {
    if (held && limit > 1) seize();
    i_here()->processor->held = held;
}

void i_give_way(void) {
    if (!I_LOAD(queued)) return;
    unsigned before = I_LOAD(turns);
    int held = i_let_go();
    while (I_LOAD(queued) && I_LOAD(turns) == before) sched_yield();
    i_take_back(held);
}

// Every processor that runs i code comes to 'i_answer' soon, where it waits for the lock.
static void ask_all(void) {
    for (int i = 0; i < I_LOAD(started); i++)
        if (!I_LOAD(i_processors[i].asked)) __atomic_store_n(&i_processors[i].asked, 1, __ATOMIC_SEQ_CST);
}

void i_stop(void) {
    i_lock();
    __atomic_store_n(&stopping, true, __ATOMIC_SEQ_CST);
    while (__atomic_load_n(&busy, __ATOMIC_ACQUIRE) > 1) {
        ask_all();
        sched_yield();
    }
}

void i_go_on(void) {
    I_STORE(stopping, false);
    i_unlock();
}

// Leaves the stack of a task, which has the lock. The processor that continues it has the lock, too.
static void leave(void) {
    Processor *p = i_here()->processor;
    int held = p->held;
    p->held = 1;
    i_suspend();
    i_here()->processor->held = held;
}

// A clock keeps a min-heap of deadlines. A task stores its slot so a
// cancellation or I/O event can remove it. Slot zero means no timer.
typedef struct {
    Task *task;
    int64_t wake;
    uint64_t order;
} Timer;

typedef struct {
    Timer *items;
    size_t size, capacity;
} Timers;

static Timers timers;

static bool earlier(Timer a, Timer b) { return a.wake < b.wake || (a.wake == b.wake && a.order < b.order); }

static void place(Timers *q, size_t index, Timer timer) {
    q->items[index] = timer;
    timer.task->timer = index;
}

// A new entry starts at the end. When a task wakes, the last entry
// takes its place and can move in either direction.
static void fill(Timers *q, size_t index, Timer timer) {
    while (index > 1 && earlier(timer, q->items[index / 2])) {
        place(q, index, q->items[index / 2]);
        index /= 2;
    }
    while (index * 2 <= q->size) {
        size_t child = index * 2;
        if (child < q->size && earlier(q->items[child + 1], q->items[child])) child++;
        if (!earlier(q->items[child], timer)) break;
        place(q, index, q->items[child]);
        index = child;
    }
    place(q, index, timer);
}

static void add_timer(Timers *q, Task *task, int64_t wake) {
    static uint64_t order;
    if (q->size == q->capacity) {
        q->capacity = q->capacity ? 2 * q->capacity : 8;
        q->items = realloc(q->items, (q->capacity + 1) * sizeof *q->items);
        if (!q->items) abort();
    }
    I_STORE(q->size, q->size + 1);
    fill(q, q->size, (Timer) {task, wake, ++order});
}

static void remove_timer(Timers *q, Task *task) {
    size_t end = q->size;
    I_STORE(q->size, end - 1);
    if (task->timer != end) fill(q, task->timer, q->items[end]);
    task->timer = 0;
}

// Each virtual clock counts the tasks that can still make progress. A nested
// clock, a real timer, I/O, or a wait on an outside queue keeps the count up.
// Unrelated tasks (in particular the test runner) have no say in this clock.
//
// Its tasks run one at a time, so that a test does the same each time. 'turn' is the one that runs or is ready to, and
// 'next' are those that could run as well.
struct World {
    uint64_t id;
    size_t tasks, active;
    Timers timers;
    Task *turn, *next, **last;
};

uint64_t i_world(void) { return i_current->world ? i_current->world->id : 0; }

static void put(Task *task, bool first) {
    task->next = first ? ready : NULL;
    if (first) {
        if (!ready) last = &task->next;
        I_STORE(ready, task);
    } else {
        I_STORE(*last, task);
        last = &task->next;
    }
}

static void enqueue(Task *task, bool first) {
    World *world = task->world;
    task->running = true;
    if (!world || !world->turn || world->turn == task) {
        if (world) world->turn = task;
        put(task, first);
    } else if (first) {
        task->next = world->next;
        if (!world->next) world->last = &task->next;
        I_STORE(world->next, task);
    } else {
        task->next = NULL;
        I_STORE(*world->last, task);
        world->last = &task->next;
    }
    i_ask();
    // The task that has the turn can run on another processor.
    Processor *other = world ? world->turn->on : NULL;
    if (other) __atomic_store_n(&other->asked, 1, __ATOMIC_SEQ_CST);
}

// The running task stops for now, or leaves its world.
static void pass_turn(Task *task) {
    World *world = task->world;
    if (!world || world->turn != task) return;
    Task *next = world->turn = world->next;
    if (!next) return;
    I_STORE(world->next, next->next);
    if (!world->next) world->last = &world->next;
    put(next, false);
}

World *i_enter_clock(void) {
    I_LOCKED;
    static uint64_t serial;
    World *previous = i_current->world;
    World *world = malloc(sizeof *world);
    if (!world) abort();
    *world = (World) {.id = ++serial, .tasks = 1, .active = 1, .turn = i_current};
    world->last = &world->next;
    pass_turn(i_current);
    i_current->world = world;
    return previous;
}

static void pause_world(World *world) {
    if (--world->active) return;
    if (world->timers.size) {
        // Wake just one. It may cancel the next sleeper, even at the same time.
        Timer first = world->timers.items[1];
        i_write(first.task->clock, i_int(first.wake));
        i_wake(first.task);
        return;
    }
    for (Task *t = waiting; t; t = t->next) {
        if (t->world != world || t->outside) continue;
        t->deadlock = true;
        i_wake(t);
        break;
    }
}

void i_leave_clock(World *previous) {
    I_LOCKED;
    World *world = i_current->world;
    pass_turn(i_current);
    i_current->world = previous;
    if (previous && previous->turn) {
        enqueue(i_current, false);
        leave();
    } else if (previous)
        previous->turn = i_current;
    if (!world) return;
    if (!--world->tasks) {
        free(world->timers.items);
        free(world);
    } else
        pause_world(world);
}

static nfds_t watching;
// The system can deliver the signal to a thread doing a lookup in C.
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "Signal notification requires lock-free integers.");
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
    fcntl(pair[0], F_SETFL, O_NONBLOCK);
    if (!i_events_watch(pair[0], POLLIN, 0)) {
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
    ask_all();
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

void i_start_task(Task *task, void (*run)(void *), void *argument) {
    if (task != root) i_begin_parallel();
    I_LOCKED;
    *task = (Task) {.run = run, .argument = argument, .context = i_shared(i_context())};
    if (i_current && i_current->world) {
        task->world = i_current->world;
        task->world->tasks++;
        task->world->active++;
    }
    enqueue(task, false);
}

void i_wake(Task *task) {
    I_LOCKED;
    if (task->running || task->finished) return;
    if (task->timer) remove_timer(task->clock ? &task->world->timers : &timers, task);
    I_STORE(watching, watching - task->count);
    if (task->internal) task->world->active++;
    task->internal = false;
    *task->previous = task->next;
    if (task->next) task->next->previous = task->previous;
    // Finish a cancelled wait before the next arrival. In a race for a
    // resource this lets the winner finish cancelling its timer first.
    enqueue(task, task->cancelled && !task->shield);
}

void i_cancel(Task *task) {
    I_LOCKED;
    __atomic_store_n(&task->cancelled, true, __ATOMIC_SEQ_CST);
    if (!task->shield) i_wake(task);
    if (task->on) __atomic_store_n(&task->on->asked, 1, __ATOMIC_SEQ_CST);
}

void i_break(Task *task) {
    I_LOCKED;
    __atomic_store_n(&task->broken, task->broken + 1, __ATOMIC_SEQ_CST);
    if (!task->shield) i_wake(task);
    if (task->on) __atomic_store_n(&task->on->asked, 1, __ATOMIC_SEQ_CST);
}

bool i_continue(void) {
    Task *task = i_current;
    if (task->deadlock) {
        task->deadlock = false;
        i_panic("Every task waits for another one, so none of them can go on.");
        // A cleanup that also waits forever is part of the same deadlock.
        i_leaving.target = 0;
        return false;
    }
    if ((I_LOAD(task->cancelled) || I_LOAD(task->broken)) && !task->shield) {
        i_leaving = (Leaving) {.why = I_CANCELLED};
        return false;
    }
    return true;
}

// ---- Processors ----

static bool polling;          // whether a processor does so now
static int64_t until;         // when it stops if nothing happens
static int sleeping, serving; // how many processors have no work, and how many tasks run
static int blocked;           // how many wait for a C function
static bool waking;           // whether a processor is on its way to the work
static bool ended;            // whether the program has
static pthread_cond_t work = PTHREAD_COND_INITIALIZER;

static void *processor(void *argument);
static int signal_pipe(void);

static void interrupt_poll(void) {
    ssize_t sent = write(signal_output, "", 1);
    (void) sent;
}

// Whether there is something to do that no processor does yet.
static bool pending(void) { return I_LOAD(ready) || (!I_LOAD(polling) && (I_LOAD(watching) || I_LOAD(timers.size))); }

// Only the first thread gets the signals of the program.
static int start_thread(pthread_t *thread, void *(*run)(void *), void *argument) {
    sigset_t ours, before;
    sigemptyset(&ours);
    sigaddset(&ours, SIGINT);
    sigaddset(&ours, SIGTERM);
    pthread_sigmask(SIG_BLOCK, &ours, &before);
    int error = pthread_create(thread, NULL, run, argument);
    pthread_sigmask(SIG_SETMASK, &before, NULL);
    return error;
}

static int working(void) { return started - sleeping - blocked - (polling && until); }

// Gets a processor for the work.
static void find_help(void) {
    if (limit == 1 || waking || working() >= limit) return;
    if (sleeping) {
        waking = true;
        pthread_cond_signal(&work);
    } else if (polling && until) {
        waking = true;
        interrupt_poll();
    } else if (started < I_PROCESSORS && !ended) {
        int n = started;
        __atomic_fetch_add(&busy, 1, __ATOMIC_RELAXED);
        if (start_thread(&threads[n], processor, &i_processors[n])) {
            __atomic_fetch_sub(&busy, 1, __ATOMIC_RELAXED);
            I_STORE(limit, n > 1 ? n : 2); // the lock stays in use
        } else {
            waking = true;
            I_STORE(started, n + 1);
        }
    }
}

// If all processors have work, each lets its tasks take turns. It would take too long to look at the time in each call, so
// a thread does nothing but ask all processors after a while, as long as one of them wants it. It has a lock of its own,
// because a single processor does not use the other one.
static unsigned ticks;
static pthread_mutex_t tick_lock = PTHREAD_MUTEX_INITIALIZER;
static int64_t served; // how many tasks have got a processor since the last tick
static bool lengthy;   // whether the tasks are worth more processors
static int resting;    // how many processors should stop, because all of them do little more than take tasks
static bool wanted, ticking, still; // still: there are no more ticks
static pthread_cond_t tick = PTHREAD_COND_INITIALIZER;
static pthread_t ticker;

// Decides whether more processors would help, or fewer. Each has to take the lock to get a task, so very short tasks end
// sooner if few processors take them. The time that all have waited for the lock says how many of them do nothing.
enum { SHORT = 2500, LONG = 10000 };

static void judge(void) {
    static int64_t before;
    int64_t now = i_nanoseconds(), time = now - before;
    int n = working();
    resting = (int) (waited / time);
    if (served * SHORT > n * time && resting < n / 2) resting = n / 2;
    lengthy = !resting && served * LONG < n * time;
    if (pending() && (lengthy || !n)) find_help();
    if (waited * 10 > time) lengthy = false;
    before = now;
    waited = served = 0;
}

static void *count_ticks(void *unused) {
    for (;;) {
        pthread_mutex_lock(&tick_lock);
        while (!wanted && !still) pthread_cond_wait(&tick, &tick_lock);
        I_STORE(wanted, false);
        pthread_mutex_unlock(&tick_lock);
        if (I_LOAD(still)) return NULL;
        nanosleep(&(struct timespec) {.tv_nsec = 1000000}, NULL);
        if (I_LOAD(limit) > 1) {
            wait_for_lock();
            judge();
            release();
        }
        I_STORE(ticks, ticks + 1);
        ask_all();
    }
}

static void want_tick(void) {
    if (I_LOAD(wanted)) return;
    pthread_mutex_lock(&tick_lock);
    I_STORE(wanted, true);
    if (ticking)
        pthread_cond_signal(&tick);
    else
        ticking = !start_thread(&ticker, count_ticks, NULL);
    pthread_mutex_unlock(&tick_lock);
}

int i_begin_blocking(void) {
    int held = i_let_go();
    if (limit == 1) return held;
    i_lock();
    blocked++;
    if (pending()) find_help();
    __atomic_fetch_sub(&busy, 1, __ATOMIC_RELEASE);
    i_unlock();
    return held;
}

void i_end_blocking(int held) {
    int error = errno;
    if (limit > 1) {
        Processor *p = i_here()->processor;
        wait_for_lock();
        p->held = 1;
        __atomic_fetch_add(&busy, 1, __ATOMIC_RELAXED);
        blocked--;
        i_unlock();
    }
    i_take_back(held);
    errno = error;
}

bool i_answer(void) {
    Processor *p = i_here()->processor;
    __atomic_store_n(&p->asked, 0, __ATOMIC_SEQ_CST);
    if (__atomic_load_n(&stopping, __ATOMIC_SEQ_CST)) {
        i_lock();
        i_unlock();
    }
    if (interrupted) {
        I_LOCKED;
        if (atomic_exchange(&interrupted, 0)) i_cancel(root);
    }
    Task *task = i_current;
    if (!i_continue()) return false;
    // A shield can end at any time.
    if (I_LOAD(task->cancelled) || I_LOAD(task->broken)) i_ask();
    if (!pending() && !(task->world && I_LOAD(task->world->next))) return true;
    if (p->ticks == I_LOAD(ticks)) {
        want_tick();
        return true;
    }
    I_LOCKED;
    pass_turn(task);
    enqueue(task, false);
    leave();
    return i_continue();
}

static bool park(bool internal, int64_t wake) {
    I_LOCKED;
    if (!i_continue()) return false;
    Task *task = i_current;
    task->running = false;
    I_STORE(watching, watching + task->count);
    task->previous = &waiting;
    task->next = waiting;
    if (waiting) waiting->previous = &task->next;
    waiting = task;
    // A virtual deadline may be negative or zero.
    if (task->clock) {
        if (task->world) add_timer(&task->world->timers, task, wake);
    } else if (wake >= 0)
        add_timer(&timers, task, wake);
    if (polling && until && !task->clock && wake >= 0 && wake < until) interrupt_poll();
    task->internal = internal && task->world;
    pass_turn(task);
    if (task->internal) pause_world(task->world);
    leave();
    return i_continue();
}

bool i_park(void) { return park(true, -1); }

static int64_t clock_time(Cell *clock) {
    I value = i_read(clock);
    int64_t time = i_to_int(value);
    i_drop(value);
    return time;
}

I i_delay(int64_t ms, Cell *clock) {
    if (ms <= 0) return i_unit;
    int64_t time = clock ? clock_time(clock) : i_ticks();
    int64_t deadline;
    if (__builtin_add_overflow(time, ms, &deadline)) return i_panic("The time to wake is out of range.");
    Task *task = i_current;
    task->clock = clock;
    bool ok = park(clock != NULL, deadline);
    task->clock = NULL;
    return ok ? i_unit : 0;
}

// What a blocked call waits for. It is on the stack of its task, and in the list of its descriptor until the call goes on.
typedef struct Interest {
    Task *task;
    struct pollfd *poll;
    struct Interest *next, **previous;
} Interest;

// Each descriptor by its number. An event with another serial number is from before the descriptor was watched last, and may
// be about a file that had the same number.
typedef struct {
    Interest *first;
    uint32_t serial;
} Descriptor;

static Descriptor *descriptors;
static int room;

// Asks the system for everything that tasks still wait for on a descriptor.
static bool attend(int fd) {
    short events = 0;
    for (Interest *i = descriptors[fd].first; i; i = i->next)
        if (!i->poll->revents) events |= i->poll->events;
    return !events || i_events_watch(fd, events, ++descriptors[fd].serial);
}

static void take_interest(Interest *own) {
    int fd = own->poll->fd;
    if (fd >= room) {
        int larger = fd < 32 ? 64 : 2 * fd;
        descriptors = realloc(descriptors, (size_t) larger * sizeof *descriptors);
        if (!descriptors) abort();
        memset(descriptors + room, 0, (size_t) (larger - room) * sizeof *descriptors);
        room = larger;
        for (int i = 0; i < room; i++)
            if (descriptors[i].first) descriptors[i].first->previous = &descriptors[i].first;
    }
    own->next = descriptors[fd].first;
    own->previous = &descriptors[fd].first;
    if (own->next) own->next->previous = &own->next;
    descriptors[fd].first = own;
}

static void lose_interest(Interest *own) {
    *own->previous = own->next;
    if (own->next) own->next->previous = own->previous;
}

// For what the system cannot watch, such as a file, or if it has no descriptor left for the list.
static bool look_repeatedly(struct pollfd *fds, nfds_t count, int64_t end, bool idle) {
    while (!poll(fds, count, 0)) {
        int64_t now = i_ticks();
        if (end >= 0 && now >= end) break;
        if (!park(idle, end >= 0 && end < now + 10 ? end : now + 10)) return false;
    }
    return i_continue();
}

static bool watch(struct pollfd *fds, nfds_t count, int timeout, bool idle) {
    I_LOCKED;
    Task *task = i_current;
    int64_t end = timeout < 0 ? -1 : i_ticks() + timeout;
    Interest own[count + 1];
    nfds_t taken = 0;
    bool watched = true;
    for (nfds_t i = 0; i < count; i++) {
        fds[i].revents = 0;
        if (fds[i].fd < 0) continue;
        own[taken] = (Interest) {.task = task, .poll = &fds[i]};
        take_interest(&own[taken++]);
        watched = watched && attend(fds[i].fd);
    }
    task->outside = fds;
    task->count = watched ? taken : 0;
    bool done = watched && park(idle, end);
    task->count = 0;
    while (taken) lose_interest(&own[--taken]);
    if (!watched) done = look_repeatedly(fds, count, end, idle);
    task->outside = false;
    return done;
}

bool i_poll(struct pollfd *fds, nfds_t count, int timeout) { return watch(fds, count, timeout, false); }

// A server listening for the next request has no work in progress. It must
// not hold back a virtual clock between two requests.
bool i_idle(struct pollfd *fd, int timeout) { return watch(fd, 1, timeout, true); }

static void happen(Event event) {
    if (event.fd == signal_input) {
        char bytes[64];
        while (read(signal_input, bytes, sizeof bytes) == sizeof bytes) {
        }
        i_events_watch(signal_input, POLLIN, 0);
        return;
    }
    Descriptor *d = &descriptors[event.fd];
    if (d->serial != event.serial) return;
    for (Interest *i = d->first; i; i = i->next) {
        if (i->poll->revents) continue;
        i->poll->revents = event.events & (short) (i->poll->events | POLLERR | POLLHUP);
        if (i->poll->revents) i_wake(i->task);
    }
    attend(event.fd);
}

static unsigned looked; // at which tick
static int passed;      // how many tasks have got a processor since

// The processor gives up the lock while it waits.
static void events(int64_t remaining) {
    int timeout = remaining > INT32_MAX ? INT32_MAX : (int) remaining;
    if (ready)
        timeout = 0;
    else if (signal_pipe() < 0 && timeout > 50)
        timeout = 50; // Check signals even when the process has run out of descriptors.
    if (interrupted) return;
    if (timeout) i_trim_stacks();
    I_STORE(until, !timeout ? 0 : i_ticks() + timeout);
    int held = 0;
    if (timeout) {
        I_STORE(polling, true);
        __atomic_fetch_sub(&busy, 1, __ATOMIC_RELEASE);
        held = i_let_go();
    }
    Event found[128];
    int count = i_events_wait(found, 128, timeout);
    int error = errno;
    if (timeout) {
        if (limit > 1) wait_for_lock();
        i_here()->processor->held = held;
        __atomic_fetch_add(&busy, 1, __ATOMIC_RELAXED);
        I_STORE(polling, false);
        waking = false;
    }
    if (count < 0 && error != EINTR) {
        fprintf(stderr, "i: The system cannot wait: %s\n", strerror(error));
        abort();
    }
    for (int i = 0; i < count; i++) happen(found[i]);
    looked = ticks;
    passed = 0;
}

static int64_t expire(void) {
    if (!timers.size) return INT64_MAX;
    Timer first = timers.items[1];
    int64_t remaining = first.wake - i_ticks();
    if (remaining > 0) return remaining;
    i_wake(first.task);
    return 0;
}

static void serve(Processor *p, Task *task) {
    p->task = task;
    task->on = p;
    p->ticks = ticks;
    serving++;
    served++;
    __atomic_store_n(&p->asked,
                     pending() || (task->world && task->world->next) || task->cancelled || task->broken || stopping ||
                         interrupted,
                     __ATOMIC_SEQ_CST);
    if (!task->stack) {
        task->stack = i_fiber(task->run, task->argument, i_move(&task->context));
        if (!task->stack) {
            fputs("i: Cannot reserve a task stack.\n", stderr);
            abort();
        }
    }
    bool done = i_resume(task->stack);
    serving--;
    task->on = NULL;
    if (done) {
        i_leave_clock(NULL);
        task->finished = true;
        task->running = false;
        i_free_fiber(task->stack);
        task->stack = NULL;
        if (task->hold) i_drop(task->hold);
    }
    p->task = NULL;
}

// The work of a processor until the program ends. It has the lock except while it runs a task or waits.
static void work_on(void *argument) {
    Processor *p = argument;
    i_lock();
    if (p != i_processors) waking = false;
    while (!ended) {
        if (atomic_exchange(&interrupted, 0)) i_cancel(root);
        int64_t remaining = expire();
        // While tasks are ready, look at the system only now and then.
        if (!polling && watching && ready && (looked != ticks || ++passed == 64)) events(0);
        bool rest = (resting && resting-- && working() > 1) || working() > limit;
        if (ready && !rest) {
            Task *next = ready;
            I_STORE(ready, next->next);
            if (!ready) last = &ready;
            if (pending()) {
                if (lengthy) find_help();
                want_tick();
            }
            serve(p, next);
        } else if (!ready && !serving && !watching && !timers.size) {
            if (!waiting) abort();
            waiting->deadlock = true;
            i_wake(waiting);
        } else if (!ready && !polling)
            events(remaining);
        else {
            if (ready) want_tick();
            I_STORE(sleeping, sleeping + 1);
            __atomic_fetch_sub(&busy, 1, __ATOMIC_RELEASE);
            while (!waking && !ended) wait_on(&work);
            __atomic_fetch_add(&busy, 1, __ATOMIC_RELAXED);
            I_STORE(sleeping, sleeping - 1);
            waking = false;
        }
    }
    i_unlock();
}

typedef struct {
    I (*start)(void);
    I result;
    Leaving reason;
} Program;

static void program(void *argument) {
    Program *p = argument;
    i_unlock();
    p->result = p->start();
    i_lock();
    p->reason = i_leave();
    ended = true;
    pthread_cond_broadcast(&work);
    pthread_mutex_lock(&tick_lock);
    I_STORE(still, true);
    pthread_cond_signal(&tick);
    pthread_mutex_unlock(&tick_lock);
    if (polling && until) interrupt_poll();
}

static void *processor(void *argument) {
    i_enter(argument, work_on, argument);
    __atomic_fetch_sub(&busy, 1, __ATOMIC_RELEASE);
    return NULL;
}

I i_main_task(I (*start)(void)) {
    Program p = {.start = start};
    Task task;
    root = &task;
    i_start_task(root, program, &p);
    struct sigaction action = {.sa_handler = interrupt}, old_int, old_term;
    sigemptyset(&action.sa_mask);
    void (*old_pipe)(int) = signal(SIGPIPE, SIG_IGN);
    sigaction(SIGINT, &action, &old_int);
    sigaction(SIGTERM, &action, &old_term);
    work_on(i_processors);
    for (int i = 1; i < started; i++) pthread_join(threads[i], NULL);
    if (ticking) pthread_join(ticker, NULL);
    signal(SIGPIPE, old_pipe);
    sigaction(SIGINT, &old_int, NULL);
    sigaction(SIGTERM, &old_term, NULL);
    if (signal_input >= 0) {
        close(signal_output);
        close(signal_input);
        signal_output = signal_input = -1;
    }
    i_events_close();
    free(descriptors);
    descriptors = NULL;
    room = 0;
    root = NULL;
    free(timers.items);
    timers = (Timers) {0};
    if (!p.result && first_signal && p.reason.why == I_CANCELLED) return i_int(128 + first_signal);
    i_leaving = p.reason;
    return p.result;
}

bool i_testing;

static void unlink_waiter(Waiters *list, Waiter *waiter) {
    *(waiter->next ? &waiter->next->previous : &list->tail) = waiter->previous;
    *(waiter->previous ? &waiter->previous->next : &list->head) = waiter->next;
}

bool i_wait_to_exchange(Waiters *list, uint64_t world, Waiter *waiter) {
    I_LOCKED;
    waiter->task = i_current;
    waiter->previous = list->tail;
    *(list->tail ? &list->tail->next : &list->head) = waiter;
    list->tail = waiter;
    bool ok = park(i_world() == world, -1);
    if (!waiter->served) {
        unlink_waiter(list, waiter);
        return ok;
    }
    // What has happened stays, even if the task has been cancelled since.
    if (!ok) i_leave();
    return true;
}

bool i_wait(Waiters *list, uint64_t world) { return i_wait_to_exchange(list, world, &(Waiter) {0}); }

Waiter *i_partner(Waiters *list) {
    for (Waiter *w = list->head; w; w = w->next) {
        Task *task = w->task;
        if (task->choice && !task->shield) return NULL;
        if (task->shield || !(task->cancelled || task->broken)) return w;
    }
    return NULL;
}

void i_serve(Waiters *list, Waiter *waiter) {
    unlink_waiter(list, waiter);
    waiter->served = true;
    i_wake(waiter->task);
}

void i_wake_first(Waiters *list) {
    I_LOCKED;
    if (list->head) i_wake(list->head->task);
}

void i_notify(Waiters *list, bool all) {
    I_LOCKED;
    for (Waiter *w = list->head; w; w = w->next) {
        if (w->task->running) continue;
        i_wake(w->task);
        if (!all) break;
    }
}
