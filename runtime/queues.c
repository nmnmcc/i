// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <stdlib.h>
#include <string.h>

typedef struct {
    Lock lock;

    enum { WAIT, SLIDE, DROP } surplus;

    size_t limit, size, capacity, start;
    I *items;
    bool closed;
    uint64_t world;
    Waiters readers, writers;
} Queue;

static I pop(Queue *q) {
    I result = q->items[q->start];
    if (++q->start == q->capacity) q->start = 0;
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
    size_t end = q->start + q->size++;
    q->items[end < q->capacity ? end : end - q->capacity] = item;
}

// Choose an option only at the point where it can commit its first queue operation.
// The other options are then cancelled before any can change a queue.
static bool choose(void) {
    if (!i_continue()) return false;
    if (!i_current->choice || i_current->shield) return true;
    I fn = i_move(&i_current->choice);
    I result = i_apply0(i_keep(fn), NULL);
    if (result) i_drop(result);
    // Another option can have been first at another queue.
    return result && i_continue();
}

// A waiter that nobody has served still owns its place until it runs. Pass the turn to the next one on both completion and
// cancellation.
static void ready(Queue *q) {
    if (q->size || q->closed) i_wake_first(&q->readers);
    if (q->size < q->limit || q->closed) i_wake_first(&q->writers);
}

// Takes the value.
static I offer(Queue *q, I value) {
    Waiter own = {.item = i_shared(value)};
    if (!q->closed && q->surplus == WAIT && (q->writers.head || q->size == q->limit)) {
        bool ok = i_wait_to_exchange(&q->writers, q->world, &own);
        if (own.served) return i_unit;
        if (!ok) goto left;
    }
    if (!choose()) goto left;
    if (q->closed) {
        i_drop(own.item);
        return i_panic("queues.offer: a value was offered to a closed queue.");
    }
    Waiter *reader = q->size ? NULL : i_partner(&q->readers);
    if (reader) {
        reader->item = own.item;
        i_serve(&q->readers, reader);
        return i_unit;
    }
    if (q->size == q->limit) {
        if (q->surplus == DROP) {
            i_drop(own.item);
            return i_unit;
        }
        i_drop(pop(q));
    }
    push(q, own.item);
    ready(q);
    return i_unit;
left:
    i_drop(own.item);
    ready(q);
    return 0;
}

static I take(Queue *q) {
    if (q->readers.head || (!q->size && !q->closed)) {
        Waiter own = {0};
        bool ok = i_wait_to_exchange(&q->readers, q->world, &own);
        if (own.served) return i_optional(own.item);
        if (!ok) goto left;
    }
    if (!choose()) goto left;
    I item = q->size ? pop(q) : 0;
    Waiter *writer = q->closed || q->size == q->limit ? NULL : i_partner(&q->writers);
    if (writer) {
        push(q, writer->item);
        i_serve(&q->writers, writer);
    }
    ready(q);
    return i_optional(item);
left:
    ready(q);
    return 0;
}

static Queue *queue_of(I self) { return ((Host *) I_CAPTURED(self, 0))->pointer; }

static I offering(I self, I item, I b, I c, I d, Services *s, Sites sites) {
    Queue *q = queue_of(self);
    i_hold(&q->lock);
    I result = offer(q, item);
    i_let();
    i_drop(self);
    i_drop_services(s);
    return result;
}

static I taking(I self, I a, I b, I c, I d, Services *s, Sites sites) {
    Queue *q = queue_of(self);
    i_hold(&q->lock);
    I result = take(q);
    i_let();
    i_drop(self);
    i_drop_services(s);
    return result;
}

static I closing(I self, I a, I b, I c, I d, Services *s, Sites sites) {
    Queue *q = queue_of(self);
    i_hold(&q->lock);
    q->closed = true;
    ready(q);
    i_notify(&q->writers, true);
    i_let();
    i_drop(self);
    i_drop_services(s);
    return i_unit;
}

// The same for callers that pass a set.
static I offering_any(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    I item = i_keep(I_FIELD(args, 0));
    i_drop(args);
    return offering(self, item, 0, 0, 0, s, sites);
}

static I taking_any(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    i_drop(args);
    return taking(self, 0, 0, 0, 0, s, sites);
}

static I closing_any(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    i_drop(args);
    return closing(self, 0, 0, 0, 0, s, sites);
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
    static const Code codes[] = {{offering, offering_any, 1, 1, "offer"},
                                 {taking, taking_any, 0, 1, "take"},
                                 {closing, closing_any, 0, 1, "close"}};
    for (int i = 0; i < 3; i++) {
        I fn = i_function(&codes[i]);
        I_CAPTURED(fn, 0) = i_keep(ref);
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
