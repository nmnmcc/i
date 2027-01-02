// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <stdlib.h>
#include <string.h>

typedef struct {
    enum { WAIT, SLIDE, DROP } surplus;

    size_t limit, size, capacity, start;
    I *items;
    bool closed;
    uint64_t world;
    Waiters readers, writers;
} Queue;

static I pop(Queue *q) {
    I result = q->items[q->start];
    q->start = (q->start + 1) % q->capacity;
    q->size--;
    return result;
}

static void release(void *pointer) {
    Queue *q = pointer;
    while (q->size) i_drop(pop(q));
    free(q->items);
    free(q);
}

static void push(Queue *q, I item) {
    if (q->size == q->capacity) {
        size_t capacity = q->capacity ? 2 * q->capacity : 8;
        if (capacity > q->limit) capacity = q->limit;
        I *items = calloc(capacity, sizeof(I));
        if (!items) abort();
        for (size_t i = 0; i < q->size; i++) items[i] = q->items[(q->start + i) % q->capacity];
        free(q->items);
        q->items = items;
        q->start = 0;
        q->capacity = capacity;
    }
    q->items[(q->start + q->size++) % q->capacity] = item;
}

// Choose an option only at the point where it can commit its first queue operation.
// The other options are then cancelled before any can change a queue.
static bool choose(void) {
    if (!i_continue()) return false;
    if (!i_current->choice || i_current->shield) return true;
    I fn = i_move(&i_current->choice);
    I result = i_apply0(i_keep(fn), NULL);
    if (result) i_drop(result);
    return result != 0;
}

// A ready waiter still owns its place until it runs. Pass the turn to the
// next waiter on both completion and cancellation.
static void ready(Queue *q) {
    if (q->size || q->closed) i_wake_first(&q->readers);
    if (q->size < q->limit || q->closed) i_wake_first(&q->writers);
}

static I offer(Queue *q, I item) {
    if (!q->closed && q->surplus == WAIT && (q->writers.head || q->size == q->limit) &&
        !i_wait(&q->writers, q->world)) {
        ready(q);
        return 0;
    }
    if (!choose()) {
        ready(q);
        return 0;
    }
    if (q->closed) return i_panic("queues.offer: a value was offered to a closed queue.");
    if (q->size == q->limit) {
        if (q->surplus == DROP) return i_unit;
        i_drop(pop(q));
    }
    push(q, i_keep(i_shared(item)));
    ready(q);
    return i_unit;
}

static I take(Queue *q) {
    if ((q->readers.head || (!q->size && !q->closed)) && !i_wait(&q->readers, q->world)) {
        ready(q);
        return 0;
    }
    if (!choose()) {
        ready(q);
        return 0;
    }
    I item = q->size ? pop(q) : 0;
    ready(q);
    return i_optional(item);
}

static I pass(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    I_LOCKED;
    Queue *q = ((Host *) I_CAPTURED(self, 0))->pointer;
    I result;
    switch (i_to_int(I_CAPTURED(self, 1))) {
    case 0:
        result = offer(q, I_FIELD(args, 0));
        break;
    case 1:
        result = take(q);
        break;
    default:
        q->closed = true;
        ready(q);
        i_notify(&q->writers, true);
        result = i_unit;
    }
    i_drop(self);
    i_drop(args);
    i_drop_services(s);
    return result;
}

I i_p_open_queue(I capacity, I surplus, Services *s) {
    Queue *queue = calloc(1, sizeof *queue);
    if (!queue) abort();
    queue->world = i_world();
    queue->limit = (size_t) i_to_int(capacity);
    i_drop(capacity);
    char *name = i_c_string(surplus);
    if (name && !strcmp(name, "is_dropped")) queue->surplus = DROP;
    if (name && !strcmp(name, "replaces_the_oldest")) queue->surplus = SLIDE;
    free(name);
    I ref = i_host(queue, release);
    I result = i_set(i_shape(0, NULL, 3, 0, NULL));
    static const Code code = {NULL, pass, -1, 2, "queue"};
    for (int i = 0; i < 3; i++) {
        I fn = i_function(&code);
        I_CAPTURED(fn, 0) = i_keep(ref);
        I_CAPTURED(fn, 1) = i_int(i);
        I_FIELD(result, i) = fn;
    }
    i_drop(ref);
    return result;
}

I i_p_run_option(I others, I body, Services *s) {
    I old = i_current->choice;
    i_current->choice = others;
    I result = i_apply0(body, i_keep_services(s));
    i_current->choice = old;
    i_drop(others);
    return result;
}

// The first option of a choice is as good as random, so that a ready queue cannot starve another one. Taking turns is not
// enough: of two tasks that choose alternately, each would always begin with the same option. This is SplitMix64.
I i_p_rotation(I count, Services *s) {
    static uint64_t turn;
    uint64_t length = (uint64_t) i_to_int(count);
    i_drop(count);
    uint64_t x = __atomic_add_fetch(&turn, UINT64_C(0x9E3779B97F4A7C15), __ATOMIC_RELAXED);
    x = (x ^ x >> 30) * UINT64_C(0xBF58476D1CE4E5B9);
    x = (x ^ x >> 27) * UINT64_C(0x94D049BB133111EB);
    return i_int((int64_t) ((x ^ x >> 31) % length));
}
