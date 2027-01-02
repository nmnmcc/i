// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "events.h"
#include "tasks.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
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

// Each processor has a queue of the tasks that are ready, and tasks start and wake on the queue of the processor that does
// it. A processor without any takes half of those of another one. One without work waits for the system or sleeps, and is
// woken when a processor has more tasks than it runs.
//
// The locks here are for a few steps each. They are taken in this order: a descriptor or the timers, the clocks of tests, a
// queue, and last the list of processors without work.

static Task *root;

// ---- Queues ----

// A queue owns no task. A call that starts a task keeps it until it has ended.
typedef struct {
    Lock lock;
    Task *first, **last;
    int length;
    Task *tasks; // those that have waited here first and not ended
    uint64_t waits;
    unsigned ticks; // when the running task got its turn
    unsigned looked, passed;
    pthread_cond_t call;
    bool called;
    int next; // without work
} __attribute__((aligned(128))) Queue;

// The one more is for the tasks of processors that stop working.
static Queue queues[I_PROCESSORS + 1];

enum { LEFT = I_PROCESSORS };

static Queue *own_queue(void) { return &queues[i_here()->processor - i_processors]; }

static void put(Queue *q, Task *task, bool first) {
    i_seize(&q->lock);
    if (!q->first) q->last = &q->first;
    task->next = first ? q->first : NULL;
    if (first) {
        if (!q->first) q->last = &task->next;
        q->first = task;
    } else {
        *q->last = task;
        q->last = &task->next;
    }
    I_STORE(q->length, q->length + 1);
    i_free(&q->lock);
}

// Moves up to 'count' tasks from the start of a queue to the end of another one.
static void move(Queue *from, Queue *to, int count) {
    i_seize(&from->lock);
    Task *first = from->first, **end = &from->first;
    int moved = 0;
    for (; *end && moved < count; moved++) end = &(*end)->next;
    from->first = *end;
    *end = NULL;
    I_STORE(from->length, from->length - moved);
    i_free(&from->lock);
    if (!moved) return;
    i_seize(&to->lock);
    if (!to->first) to->last = &to->first;
    *to->last = first;
    to->last = end;
    I_STORE(to->length, to->length + moved);
    i_free(&to->lock);
}

static Task *take(Queue *q) {
    if (!I_LOAD(q->length)) return NULL;
    i_seize(&q->lock);
    Task *task = q->first;
    if (task) {
        q->first = task->next;
        I_STORE(q->length, q->length - 1);
    }
    i_free(&q->lock);
    return task;
}

static Task *take_from_others(Queue *own) {
    int count = I_LOAD(i_started), start = (int) (own - queues);
    for (int i = 0; i <= count; i++) {
        Queue *other = i ? &queues[(start + i) % count] : &queues[LEFT];
        int length = other == own ? 0 : I_LOAD(other->length);
        if (!length) continue;
        move(other, own, length > 127 ? 64 : (length + 1) / 2);
        Task *task = take(own);
        if (task) return task;
    }
    return NULL;
}

static bool any_ready(void) {
    for (int i = 0; i < I_LOAD(i_started); i++)
        if (__atomic_load_n(&queues[i].length, __ATOMIC_SEQ_CST)) return true;
    return __atomic_load_n(&queues[LEFT].length, __ATOMIC_SEQ_CST);
}

// ---- Clocks ----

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
    I_STORE(timer.task->timer, index);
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

static Timers timers;
static Lock hours;                  // for the timers of the real clock
static int64_t soonest = INT64_MAX; // the first of them
static bool polling;                // whether a processor waits for the system
static int64_t until;               // when it stops if nothing happens

static void add_timer(Timers *q, Task *task, int64_t wake) {
    static uint64_t order;
    if (q->size == q->capacity) {
        q->capacity = q->capacity ? 2 * q->capacity : 8;
        q->items = realloc(q->items, (q->capacity + 1) * sizeof *q->items);
        if (!q->items) abort();
    }
    q->size++;
    fill(q, q->size, (Timer) {task, wake, __atomic_add_fetch(&order, 1, __ATOMIC_RELAXED)});
}

static void remove_timer(Timers *q, Task *task) {
    size_t end = q->size--;
    size_t index = task->timer;
    if (index != end) fill(q, index, q->items[end]);
    __atomic_store_n(&task->timer, 0, __ATOMIC_RELEASE); // the task can end now
}

static void note_soonest(void) { I_STORE(soonest, timers.size ? timers.items[1].wake : INT64_MAX); }

// Each virtual clock counts the tasks that can still make progress. A nested
// clock, a real timer, I/O, or a wait on an outside queue keeps the count up.
// Unrelated tasks (in particular the test runner) have no say in this clock.
//
// Its tasks run one at a time, so that a test does the same each time. 'turn' is the one that runs or is ready to, and
// 'next' are those that could run as well. A task keeps its turn until it waits. Only one that takes very long gives it up
// before, because it can be one that looks again and again for what another one has to do.
struct World {
    uint64_t id;
    size_t tasks, active;
    Timers timers;
    Task *turn, *next, **last;
    int64_t used, from; // how much of the time of its processor the turn has taken, until 'from'
};

static Lock worlds;

// Only what the task itself does counts, or the order would depend on what else the computer does.
static int64_t time_of_processor(void) {
    struct timespec used;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &used);
    return used.tv_sec * INT64_C(1000) + used.tv_nsec / 1000000;
}

static void begin_turn(World *world) {
    world->used = 0;
    world->from = time_of_processor();
}

static bool lasts_long(World *world) { return world->used + time_of_processor() - world->from >= 100; }

uint64_t i_world(void) { return i_current->world ? i_current->world->id : 0; }

// ---- Waiting and waking ----

// A task that gets woken while it runs remembers it until it begins to wait the next time, because what wakes it can happen
// between its last look and its wait.
enum { RUNS, WAITS, WOKEN };

static void prompt(Processor *p) { __atomic_store_n(&p->asked, 1, __ATOMIC_SEQ_CST); }

static void enqueue_in_world(Task *task, World *world, bool first) {
    if (!world->turn || world->turn == task) {
        if (!world->turn) world->used = 0;
        world->turn = task;
        put(own_queue(), task, first);
    } else if (first) {
        task->next = world->next;
        if (!world->next) world->last = &task->next;
        I_STORE(world->next, task);
    } else {
        task->next = NULL;
        I_STORE(*world->last, task);
        world->last = &task->next;
    }
    // The task that has the turn can run on another processor.
    Processor *other = I_LOAD(world->turn->on);
    if (other) prompt(other);
}

// 'inside' says that the caller has the lock of the worlds.
static void enqueue(Task *task, bool first, bool inside) {
    World *world = task->world;
    if (world) {
        if (!inside) i_seize(&worlds);
        if (task->internal) world->active++;
        task->internal = false;
        enqueue_in_world(task, world, first);
        if (!inside) i_free(&worlds);
    } else
        put(own_queue(), task, first);
    i_ask();
}

static bool wake(Task *task, bool inside) {
    for (;;) {
        int state = __atomic_load_n(&task->state, __ATOMIC_SEQ_CST);
        if (state == WOKEN) return false;
        int next = state == WAITS ? RUNS : WOKEN;
        if (!__atomic_compare_exchange_n(&task->state, &state, next, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST))
            continue;
        if (state != WAITS) return false;
        // Finish a cancelled wait before the next arrival. In a race for a
        // resource this lets the winner finish cancelling its timer first.
        enqueue(task, I_LOAD(task->cancelled) && !I_LOAD(task->shield), inside);
        return true;
    }
}

bool i_wake(Task *task) { return wake(task, false); }

static void interrupt_wait(Task *task) {
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    if (!I_LOAD(task->shield)) i_wake(task);
    Processor *on = I_LOAD(task->on);
    if (on) prompt(on);
}

void i_cancel(Task *task) {
    __atomic_store_n(&task->cancelled, true, __ATOMIC_SEQ_CST);
    interrupt_wait(task);
}

void i_break(Task *task) {
    __atomic_fetch_add(&task->broken, 1, __ATOMIC_SEQ_CST);
    interrupt_wait(task);
}

void i_mend(Task *task) { __atomic_fetch_sub(&task->broken, 1, __ATOMIC_SEQ_CST); }

__attribute__((noinline, cold)) static bool stop_here(Task *task) {
    if (task->deadlock) {
        task->deadlock = false;
        i_panic("Every task waits for another one, so none of them can go on.");
        // A cleanup that also waits forever is part of the same deadlock.
        i_leaving.target = 0;
        return true;
    }
    if (task->shield) return false;
    i_leaving = (Leaving) {.why = I_CANCELLED};
    return true;
}

bool i_continue(void) {
    Task *task = i_current;
    return !(task->deadlock || I_LOAD(task->cancelled) || I_LOAD(task->broken)) || !stop_here(task);
}

// The running task stops for now, or leaves its world.
static void pass_turn(World *world, Task *task) {
    if (!world || world->turn != task) return;
    Task *next = world->turn = world->next;
    world->used = 0;
    if (!next) return;
    I_STORE(world->next, next->next);
    if (!world->next) world->last = &world->next;
    put(own_queue(), next, false);
}

// Wakes the task that began to wait last, of those in a world, whose lock the caller has, or of all. It is called when
// nothing else can wake them.
static void end_deadlock(World *world) {
    Task *found = NULL;
    for (int i = 0; i < I_LOAD(i_started); i++) {
        i_seize(&queues[i].lock);
        for (Task *t = queues[i].tasks; t; t = t->older) {
            if (I_LOAD(t->state) != WAITS || (world && (t->world != world || t->outside))) continue;
            if (!found || t->since > found->since) found = t;
        }
        i_free(&queues[i].lock);
    }
    if (!found) {
        if (world) return;
        abort();
    }
    found->deadlock = true;
    wake(found, world != NULL);
}

World *i_enter_clock(void) {
    static uint64_t serial;
    World *previous = i_current->world;
    World *world = malloc(sizeof *world);
    if (!world) abort();
    *world =
        (World) {.id = __atomic_add_fetch(&serial, 1, __ATOMIC_RELAXED), .tasks = 1, .active = 1, .turn = i_current};
    world->last = &world->next;
    begin_turn(world);
    i_seize(&worlds);
    pass_turn(previous, i_current);
    i_current->world = world;
    i_free(&worlds);
    return previous;
}

static void pause_world(World *world) {
    if (--world->active) return;
    if (world->timers.size) {
        // Wake just one. It may cancel the next sleeper, even at the same time.
        Timer first = world->timers.items[1];
        i_write(first.task->clock, i_int(first.wake));
        wake(first.task, true);
    } else
        end_deadlock(world);
}

// ---- Leaving a stack ----

// What the processor does with a task that has left its stack. Before that, no other one may continue it.
typedef enum { PAUSE, YIELD } Exit;

static Exit exits[I_PROCESSORS];

// Leaves the stack of a task. It has its lock again when it goes on.
static void leave(Exit how) {
    Processor *p = i_here()->processor;
    exits[p - i_processors] = how;
    i_suspend();
}

static void note_waiting(Task *task) {
    Queue *q = own_queue();
    task->since = ++q->waits;
    if (task->home) return;
    task->home = (int) (q - queues) + 1;
    i_seize(&q->lock);
    task->older = q->tasks;
    if (task->older) task->older->newer = task;
    q->tasks = task;
    i_free(&q->lock);
}

// The processor has left the stack, and keeps the lock of the task until it is where it can be found.
static void put_aside(Task *task, Exit how) {
    Processor *p = i_here()->processor;
    Held held = task->held = i_take_down(p);
    World *world = task->world;
    bool again = how == YIELD;
    if (world) i_seize(&worlds);
    if (world && world->turn == task) {
        if (!again || lasts_long(world))
            pass_turn(world, task);
        else
            world->used += time_of_processor() - world->from;
    }
    if (!again) {
        note_waiting(task);
        int state = RUNS;
        again = !__atomic_compare_exchange_n(&task->state, &state, WAITS, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
        if (!again && world && task->internal) pause_world(world);
    }
    if (again) {
        if (how == PAUSE) task->internal = false;
        enqueue(task, false, world != NULL);
    }
    if (world) i_free(&worlds);
    // From here on, another processor can run the task, as soon as it gets the lock.
    if (held.lock) i_free(held.lock);
}

static void leave_world(World *world, Task *task) {
    pass_turn(world, task);
    if (--world->tasks) {
        pause_world(world);
        return;
    }
    free(world->timers.items);
    free(world);
}

void i_leave_clock(World *previous) {
    World *world = i_current->world;
    if (!world && !previous) return;
    i_seize(&worlds);
    i_current->world = previous;
    bool waits = previous && previous->turn;
    if (previous && !waits) {
        previous->turn = i_current;
        begin_turn(previous);
    }
    if (world) leave_world(world, i_current);
    i_free(&worlds);
    if (waits) leave(YIELD);
}

static void begin_to_wait(Task *task) {
    __atomic_store_n(&task->state, RUNS, __ATOMIC_SEQ_CST);
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
}

static void interrupt_poll(void);

// 'begin_to_wait' comes before the last look at what the task waits for, if no lock guards that.
static bool wait_until(bool internal, int64_t wake_at) {
    Task *task = i_current;
    if (!i_continue()) return false;
    task->internal = internal && task->world;
    if (task->clock) {
        i_seize(&worlds);
        if (task->world) add_timer(&task->world->timers, task, wake_at);
        i_free(&worlds);
    } else if (wake_at >= 0) {
        i_seize(&hours);
        add_timer(&timers, task, wake_at);
        note_soonest();
        bool sooner = I_LOAD(polling) && wake_at < until;
        i_free(&hours);
        if (sooner) interrupt_poll();
    }
    leave(PAUSE);
    if (__atomic_load_n(&task->timer, __ATOMIC_ACQUIRE)) {
        Lock *lock = task->clock ? &worlds : &hours;
        i_seize(lock);
        if (task->timer) remove_timer(task->clock ? &task->world->timers : &timers, task);
        if (!task->clock) note_soonest();
        i_free(lock);
    }
    return i_continue();
}

static bool park(bool internal, int64_t wake_at) {
    begin_to_wait(i_current);
    return wait_until(internal, wake_at);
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

// Wakes the tasks whose time has come. They remove their timers themselves, and the next ones come first until then.
static void expire(void) {
    if (I_LOAD(soonest) == INT64_MAX) return;
    int64_t now = i_ticks();
    if (I_LOAD(soonest) > now) return;
    i_seize(&hours);
    while (timers.size && timers.items[1].wake <= now) {
        Task *task = timers.items[1].task;
        i_wake(task);
        remove_timer(&timers, task);
    }
    note_soonest();
    i_free(&hours);
}

// ---- Waiting for the system ----

static int watching; // how many calls do

// The system can deliver the signal to a thread doing a lookup in C.
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "Signal notification requires lock-free integers.");
static atomic_int interrupted, first_signal;
static int signal_input = -1;
static atomic_int signal_output = -1;

int i_pipe(int ends[2]) {
    int pair[2];
    if (pipe(pair)) return -1;
    ends[0] = i_own_descriptor(pair[0]);
    ends[1] = i_own_descriptor(pair[1]);
    if (ends[0] >= 0 && ends[1] >= 0) return 0;
    int error = errno;
    for (int i = 0; i < 2; i++)
        if (ends[i] >= 0) close(ends[i]);
    errno = error;
    return -1;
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
    i_ask_all();
    int fd = signal_output;
    if (fd >= 0) {
        int saved = errno;
        ssize_t sent = write(fd, "", 1);
        (void) sent;
        errno = saved;
    }
}

static void interrupt_poll(void) {
    ssize_t sent = write(signal_output, "", 1);
    (void) sent;
}

int64_t i_ticks(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) abort();
    return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

// What a blocked call waits for. It is on the stack of its task, and in the list of its descriptor until the call goes on.
typedef struct Interest {
    Task *task;
    struct pollfd *poll;
    struct Interest *next, **previous;
} Interest;

// An event with another serial number is from before the descriptor was watched last, and may be about a file that had the
// same number.
typedef struct {
    Lock lock;
    Interest *first;
    uint32_t serial;
    bool kept;
    short ready, ended; // of one that is kept: what has come since somebody waited for it, and what stays
} Descriptor;

// Each descriptor by its number. The parts of the table stay where they are.
enum { PART = 256, PARTS = 4096 };

static Descriptor *descriptors[PARTS];

static Descriptor *descriptor(int fd) {
    if (fd / PART >= PARTS) return NULL;
    Descriptor **place = &descriptors[fd / PART];
    Descriptor *part = __atomic_load_n(place, __ATOMIC_ACQUIRE);
    if (!part) {
        Descriptor *made = calloc(PART, sizeof *made);
        if (!made) abort();
        if (__atomic_compare_exchange_n(place, &part, made, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
            part = made;
        else
            free(made);
    }
    return &part[fd % PART];
}

void i_keep_watch(int fd) {
    Descriptor *d = descriptor(fd);
    if (!d) return;
    i_seize(&d->lock);
    d->ready = d->ended = 0;
    d->kept = i_events_keep(fd, ++d->serial);
    i_free(&d->lock);
}

void i_end_watch(int fd) {
    Descriptor *d = descriptor(fd);
    if (!d) return;
    i_seize(&d->lock);
    d->kept = false;
    d->serial++;
    i_free(&d->lock);
}

// Gives the tasks that wait for a descriptor what is ready.
static void hand_out(Descriptor *d, short events) {
    short left = events;
    for (Interest *i = d->first; i; i = i->next) {
        if (i->poll->revents) continue;
        i->poll->revents = events & (short) (i->poll->events | POLLERR | POLLHUP);
        left &= (short) ~i->poll->revents;
        if (i->poll->revents) i_wake(i->task);
    }
    d->ready = left | d->ended;
}

// Asks the system for everything that tasks still wait for on a descriptor.
static bool attend(Descriptor *d, int fd) {
    if (d->kept) return true;
    short events = 0;
    for (Interest *i = d->first; i; i = i->next)
        if (!i->poll->revents) events |= i->poll->events;
    return !events || i_events_watch(fd, events, ++d->serial);
}

static bool take_interest(Interest *own) {
    int fd = own->poll->fd;
    Descriptor *d = descriptor(fd);
    if (!d) return false;
    i_seize(&d->lock);
    own->next = d->first;
    own->previous = &d->first;
    if (own->next) own->next->previous = &own->next;
    d->first = own;
    bool watched = attend(d, fd);
    if (d->kept) hand_out(d, d->ready);
    i_free(&d->lock);
    return watched;
}

static void lose_interest(Interest *own) {
    if (!own->previous) return;
    Descriptor *d = descriptor(own->poll->fd);
    i_seize(&d->lock);
    *own->previous = own->next;
    if (own->next) own->next->previous = own->previous;
    i_free(&d->lock);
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
    Task *task = i_current;
    int64_t end = timeout < 0 ? -1 : i_ticks() + timeout;
    Interest own[count + 1];
    bool watched = true;
    task->outside = fds;
    begin_to_wait(task);
    for (nfds_t i = 0; i < count; i++) {
        fds[i].revents = 0;
        own[i] = (Interest) {.task = task, .poll = &fds[i]};
        if (fds[i].fd >= 0) watched = take_interest(&own[i]) && watched;
    }
    if (count) __atomic_fetch_add(&watching, 1, __ATOMIC_SEQ_CST);
    bool done = watched && wait_until(idle, end);
    if (count) __atomic_fetch_sub(&watching, 1, __ATOMIC_SEQ_CST);
    for (nfds_t i = 0; i < count; i++) lose_interest(&own[i]);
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
    Descriptor *d = descriptor(event.fd);
    i_seize(&d->lock);
    if (d->serial == event.serial) {
        if (d->kept) d->ended |= event.ended;
        hand_out(d, d->kept ? event.events | d->ready | d->ended : event.events);
        attend(d, event.fd);
    }
    i_free(&d->lock);
}

static void look(int timeout) {
    Event found[128];
    int count = i_events_wait(found, 128, timeout);
    int error = errno;
    if (timeout) i_be_active();
    if (count < 0 && error != EINTR) {
        fprintf(stderr, "i: The system cannot wait: %s\n", strerror(error));
        abort();
    }
    for (int i = 0; i < count; i++) happen(found[i]);
}

// ---- Processors ----

static pthread_mutex_t list = PTHREAD_MUTEX_INITIALIZER; // for what follows
static int idle = -1;                                    // the first processor that sleeps
static int resting;                                      // how many sleep or wait for the system
static int blocked;                                      // how many wait for a C function
static int limit = 1;                                    // how many work at a time
static bool waking;                                      // whether one is on its way to the work
static bool ended;                                       // whether the program has
static pthread_t threads[I_PROCESSORS];

void i_limit_processors(int n) { limit = n; }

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

static void *processor(void *argument);

// There are more tasks than the processors run.
static void find_help(void) {
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    if (limit == 1 || I_LOAD(waking)) return;
    if (!I_LOAD(resting) && I_LOAD(i_started) - I_LOAD(blocked) >= limit) return;
    pthread_mutex_lock(&list);
    if (I_LOAD(waking) || ended) {
    } else if (idle >= 0) {
        Queue *q = &queues[idle];
        idle = q->next;
        I_STORE(resting, resting - 1);
        I_STORE(waking, true);
        q->called = true;
        pthread_cond_signal(&q->call);
    } else if (polling) {
        I_STORE(waking, true);
        interrupt_poll();
    } else if (i_started - blocked < limit && i_started < I_PROCESSORS) {
        int n = i_started;
        I_STORE(waking, true);
        __atomic_store_n(&i_started, n + 1, __ATOMIC_SEQ_CST);
        if (start_thread(&threads[n], processor, &i_processors[n])) {
            __atomic_store_n(&i_started, n, __ATOMIC_SEQ_CST);
            limit = n > 1 ? n : 2; // the locks stay in use
            I_STORE(waking, false);
        }
    }
    pthread_mutex_unlock(&list);
}

// It would take too long to look at the time in each call, so a thread does nothing but ask all processors after a while, as
// long as one of them wants it.
static unsigned ticks;
static pthread_mutex_t tick_lock = PTHREAD_MUTEX_INITIALIZER;
static bool wanted, ticking, still; // still: there are no more ticks
static pthread_cond_t tick = PTHREAD_COND_INITIALIZER;
static pthread_t ticker;

static void *count_ticks(void *unused) {
    for (;;) {
        pthread_mutex_lock(&tick_lock);
        while (!wanted && !still) pthread_cond_wait(&tick, &tick_lock);
        I_STORE(wanted, false);
        pthread_mutex_unlock(&tick_lock);
        if (I_LOAD(still)) return NULL;
        nanosleep(&(struct timespec) {.tv_nsec = 1000000}, NULL);
        I_STORE(ticks, ticks + 1);
        i_ask_all();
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

// Whether the processor should not run its task for too long.
static bool pending(Queue *q) {
    return I_LOAD(q->length) || I_LOAD(queues[LEFT].length) ||
           (!I_LOAD(polling) && (I_LOAD(watching) || I_LOAD(soonest) != INT64_MAX));
}

// The tasks of a processor that stops working are for the others.
static void leave_tasks(Queue *q) {
    if (!I_LOAD(q->length)) return;
    move(q, &queues[LEFT], INT_MAX);
    find_help();
}

Held i_begin_blocking(void) {
    Held held = i_let_go();
    if (limit == 1) return held;
    __atomic_fetch_add(&blocked, 1, __ATOMIC_SEQ_CST);
    leave_tasks(own_queue());
    i_be_calm();
    return held;
}

void i_end_blocking(Held held) {
    int error = errno;
    if (limit > 1) {
        i_be_active();
        __atomic_fetch_sub(&blocked, 1, __ATOMIC_SEQ_CST);
    }
    i_take_back(held);
    errno = error;
}

bool i_answer(void) {
    Processor *p = i_here()->processor;
    __atomic_store_n(&p->asked, 0, __ATOMIC_SEQ_CST);
    i_make_way();
    if (interrupted && atomic_exchange(&interrupted, 0)) i_cancel(root);
    Task *task = i_current;
    if (!i_continue()) return false;
    // A shield can end at any time.
    if (I_LOAD(task->cancelled) || I_LOAD(task->broken)) i_ask();
    Queue *q = own_queue();
    World *world = task->world;
    bool others = pending(q);
    if (!others && !(world && I_LOAD(world->next))) return true;
    if (q->ticks == I_LOAD(ticks) || (!others && !lasts_long(world))) {
        want_tick();
        return true;
    }
    leave(YIELD);
    return i_continue();
}

// ---- Tasks ----

void i_start_task(Task *task, void (*run)(void *), void *argument, Countdown *countdown) {
    if (task != root) i_begin_parallel();
    Processor *p = i_here()->processor;
    *task = (Task) {.run = run, .argument = argument, .context = i_shared(i_context()), .countdown = countdown};
    task->held.times = p->locks != 0;
    task->held.lock = p->locks ? p->held[p->locks - 1].lock : NULL;
    if (i_current && i_current->world) {
        i_seize(&worlds);
        task->world = i_current->world;
        task->world->tasks++;
        task->world->active++;
        i_free(&worlds);
    }
    enqueue(task, false, false);
}

static void count_down(Countdown *c) {
    int64_t left = __atomic_load_n(&c->left, __ATOMIC_RELAXED);
    while (left > 1)
        if (__atomic_compare_exchange_n(&c->left, &left, left - 1, true, __ATOMIC_RELEASE, __ATOMIC_RELAXED)) return;
    I_HOLDS(c->lock);
    if (!__atomic_sub_fetch(&c->left, 1, __ATOMIC_ACQ_REL)) i_wake(c->owner);
}

// Who waits for the task can free it as soon as its lock is given up. It wakes that one, and only then leaves the world of
// both, or nothing there would seem able to go on. Until then, 'nobody' has its turn.
static void finish(Processor *p, Task *task) {
    static Task nobody;
    World *world = task->world;
    if (world) {
        i_seize(&worlds);
        if (world->turn == task) world->turn = &nobody;
        i_free(&worlds);
    }
    if (task->home) {
        Queue *home = &queues[task->home - 1];
        i_seize(&home->lock);
        if (task->older) task->older->newer = task->newer;
        *(task->newer ? &task->newer->older : &home->tasks) = task->older;
        i_free(&home->lock);
    }
    i_free_fiber(task->stack);
    task->stack = NULL;
    I hold = task->hold;
    Countdown *countdown = task->countdown;
    task->finished = true;
    p->task = NULL;
    i_let_go();
    if (countdown) count_down(countdown);
    if (hold) i_drop(hold);
    if (world) {
        i_seize(&worlds);
        leave_world(world, &nobody);
        i_free(&worlds);
    }
}

static void serve(Processor *p, Queue *q, Task *task) {
    i_take_back(task->held);
    p->task = task;
    if (task->world) task->world->from = time_of_processor();
    I_STORE(task->on, p);
    q->ticks = I_LOAD(ticks);
    bool more = pending(q);
    if (more) want_tick();
    __atomic_store_n(&p->asked,
                     more || (task->world && I_LOAD(task->world->next)) || I_LOAD(task->cancelled) ||
                         I_LOAD(task->broken) || interrupted,
                     __ATOMIC_SEQ_CST);
    i_make_way();
    if (!task->stack) {
        task->stack = i_fiber(task->run, task->argument, i_move(&task->context));
        if (!task->stack) {
            fputs("i: Cannot reserve a task stack.\n", stderr);
            abort();
        }
    }
    bool done = i_resume(task->stack);
    I_STORE(task->on, NULL);
    if (done)
        finish(p, task);
    else {
        put_aside(task, exits[p - i_processors]);
        p->task = NULL;
    }
}

// ---- The work of a processor ----

// Waits for the system in place of all others.
static void wait_for_events(bool signals) {
    i_trim_stacks();
    i_seize(&hours);
    int64_t now = i_ticks();
    int64_t time = soonest == INT64_MAX ? INT32_MAX : soonest > now ? soonest - now : 0;
    int timeout = time > INT32_MAX ? INT32_MAX : (int) time;
    // Check signals even when the process has run out of descriptors.
    if (!signals && timeout > 50) timeout = 50;
    until = now + timeout;
    i_free(&hours);
    if (timeout) i_be_calm();
    look(timeout);
    i_seize(&hours);
    until = INT64_MIN;
    i_free(&hours);
}

// Waits until there may be something to do. 'surplus' says that enough others work.
static void rest(Queue *q, bool surplus) {
    pthread_mutex_lock(&list);
    __atomic_store_n(&resting, resting + 1, __ATOMIC_SEQ_CST);
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    bool others = resting < i_started || blocked;
    if (ended || interrupted || (any_ready() && !surplus)) {
        I_STORE(resting, resting - 1);
        pthread_mutex_unlock(&list);
    } else if (!others && !I_LOAD(watching) && I_LOAD(soonest) == INT64_MAX) {
        I_STORE(resting, resting - 1);
        pthread_mutex_unlock(&list);
        end_deadlock(NULL);
    } else if (polling) {
        q->next = idle;
        idle = (int) (q - queues);
        q->called = false;
        i_be_calm();
        while (!q->called && !ended) pthread_cond_wait(&q->call, &list);
        pthread_mutex_unlock(&list);
        i_be_active();
    } else {
        I_STORE(polling, true);
        bool signals = signal_pipe() >= 0;
        pthread_mutex_unlock(&list);
        // A signal before there was a pipe has only left its number.
        if (!interrupted) wait_for_events(signals);
        pthread_mutex_lock(&list);
        I_STORE(polling, false);
        I_STORE(resting, resting - 1);
        pthread_mutex_unlock(&list);
    }
}

static void work_on(void *argument) {
    Processor *p = argument;
    Queue *q = own_queue();
    bool arrives = p != i_processors; // whether another one may have called it
    i_be_active();
    while (!I_LOAD(ended)) {
        if (interrupted && atomic_exchange(&interrupted, 0)) i_cancel(root);
        if (I_LOAD(i_started) - I_LOAD(resting) - I_LOAD(blocked) > limit) {
            leave_tasks(q);
            rest(q, true);
        }
        // While there are tasks, look at the rest only now and then.
        Task *task = NULL;
        if (q->looked != I_LOAD(ticks) || ++q->passed == 64) {
            q->looked = I_LOAD(ticks);
            q->passed = 0;
            expire();
            if (I_LOAD(watching) && !I_LOAD(polling)) look(0);
            task = take(&queues[LEFT]);
        }
        if (!task) task = take(q);
        if (!task) {
            expire();
            task = take(q);
        }
        if (!task) task = take_from_others(q);
        // Who started a task meanwhile has relied on this one to come.
        bool more = false;
        if (arrives) {
            I_STORE(waking, false);
            more = task && any_ready();
        }
        arrives = !task;
        if (!task) {
            rest(q, false);
            continue;
        }
        if (more || I_LOAD(q->length)) find_help();
        serve(p, q, task);
    }
    i_be_calm();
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
    pthread_mutex_lock(&list);
    I_STORE(ended, true);
    for (int i = idle; i >= 0; i = queues[i].next) pthread_cond_signal(&queues[i].call);
    bool waits = polling;
    pthread_mutex_unlock(&list);
    if (waits && signal_output >= 0) interrupt_poll();
    pthread_mutex_lock(&tick_lock);
    I_STORE(still, true);
    pthread_cond_signal(&tick);
    pthread_mutex_unlock(&tick_lock);
}

static void *processor(void *argument) {
    i_enter(argument, work_on, argument);
    return NULL;
}

I i_main_task(I (*start)(void)) {
    for (int i = 0; i < I_PROCESSORS; i++) pthread_cond_init(&queues[i].call, NULL);
    Program p = {.start = start};
    Task task;
    root = &task;
    i_lock();
    i_start_task(root, program, &p, NULL);
    i_unlock();
    struct sigaction action = {.sa_handler = interrupt}, old_int, old_term;
    sigemptyset(&action.sa_mask);
    void (*old_pipe)(int) = signal(SIGPIPE, SIG_IGN);
    sigaction(SIGINT, &action, &old_int);
    sigaction(SIGTERM, &action, &old_term);
    work_on(i_processors);
    for (int i = 1; i < i_started; i++) pthread_join(threads[i], NULL);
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
    for (int i = 0; i < PARTS; i++) {
        free(descriptors[i]);
        descriptors[i] = NULL;
    }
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
    if (list->head) i_wake(list->head->task);
}

void i_notify(Waiters *list, bool all) {
    for (Waiter *w = list->head; w; w = w->next)
        if (i_wake(w->task) && !all) break;
}
