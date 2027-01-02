// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Memory, shapes, services, calls, patterns, and what works on values of every kind: '==', 'compare', 'hash', and 'show'.
// Nothing here calls itself for a part of a value, so that a value can be as deep as memory allows.
#include "native.h"

#include <pthread.h>
#include <sched.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// ---- Memory ----

// The sanitizer finds the use of a freed object only if the object goes back to 'malloc'.
#if defined(__has_feature)
#if __has_feature(address_sanitizer)
#define I_GIVES_BACK 1
#endif
#endif
#ifndef I_GIVES_BACK
#define I_GIVES_BACK 0
#endif

enum { CHUNK = 1 << 20 };

static void *check(void *memory) {
    if (I_LIKELY(memory != 0)) return memory;
    fputs("Unhandled error: There is no memory left.\n", stderr);
    exit(134);
}

// The step of a size, which becomes the size of the whole step.
static uint16_t step_of(size_t *size) {
    if (*size <= 16 * I_STEPS) {
        size_t step = (*size + 15) / 16;
        *size = step * 16;
        return (uint16_t) step;
    }
    int power = 63 - __builtin_clzll(*size - 1);
    size_t base = (size_t) 1 << power, part = base / 8, parts = (*size - 1 - base) / part + 1;
    *size = base + parts * part;
    return (uint16_t) (I_STEPS + (size_t) (power - 9) * 8 + parts);
}

size_t i_room(const Object *o) {
    if (o->room <= I_STEPS) return (size_t) o->room * 16;
    size_t above = o->room - I_STEPS - 1, base = (size_t) 1 << (9 + above / 8);
    return base + (above % 8 + 1) * (base / 8);
}

// What several processors use together has this lock: the pool, and the cells that several tasks can reach.
static pthread_mutex_t together = PTHREAD_MUTEX_INITIALIZER;

// A processor that frees what others have made would collect all memory. So after some shared objects of a size, it gives
// its list of that size to the pool, where a processor without any looks first.
typedef struct Batch {
    Freed *next;
    struct Batch *more;
} Batch;

static Batch *pool[I_STEPS + 1];

enum { HANDFUL = 256 };

static __attribute__((noinline)) void hand_over(Processor *p, int step) {
    p->foreign[step] = 0;
    Batch *batch = (Batch *) p->freed[step];
    if (!batch) return;
    p->freed[step] = NULL;
    pthread_mutex_lock(&together);
    batch->more = pool[step];
    I_STORE(pool[step], batch);
    pthread_mutex_unlock(&together);
}

static Object *from_pool(Processor *p, int step) {
    if (I_LIKELY(!I_LOAD(pool[step]))) return NULL;
    pthread_mutex_lock(&together);
    Batch *batch = pool[step];
    if (batch) I_STORE(pool[step], batch->more);
    pthread_mutex_unlock(&together);
    if (!batch) return NULL;
    p->freed[step] = batch->next;
    Object *o = (Object *) batch;
    o->room = (uint16_t) step;
    return o;
}

Object *i_more(size_t size) {
    uint16_t step = step_of(&size);
    Object *o;
    if (I_GIVES_BACK || step > I_STEPS) {
        o = check(malloc(size));
    } else {
        Processor *p = i_here()->processor;
        if ((o = from_pool(p, step))) return o;
        if ((size_t) (p->chunk_end - p->chunk) < size) {
            p->chunk = check(malloc(CHUNK));
            p->chunk_end = p->chunk + CHUNK;
        }
        o = (Object *) p->chunk;
        p->chunk += size;
    }
    o->room = step;
    return o;
}

static Cells common = {.threshold = 256};
bool i_several;

// The cells of the running stack. One processor needs only one list.
static Cells *cells_here(void) { return i_several ? &i_here()->cells : &common; }

static void link_cell(Cells *cells, Cell *cell) {
    cell->back = &cells->first;
    cell->next = cells->first;
    if (cell->next) cell->next->back = &cell->next;
    cells->first = cell;
    I_STORE(cells->count, cells->count + 1);
}

static void unlink_cell(Cells *cells, Cell *cell) {
    *cell->back = cell->next;
    if (cell->next) cell->next->back = cell->back;
    I_STORE(cells->count, cells->count - 1);
}

static __attribute__((noinline)) void forget(Cell *cell) {
    bool shared = cell->object.flags & I_COMMON;
    if (shared) pthread_mutex_lock(&together);
    unlink_cell(shared ? &common : cells_here(), cell);
    if (shared) pthread_mutex_unlock(&together);
}

static inline void give(Processor *p, Object *o) {
    if (o->kind == I_CELL) forget((Cell *) o);
    I_STORE(p->live, p->live - 1);
    if (I_GIVES_BACK || o->room > I_STEPS) {
        free(o);
        return;
    }
    Freed **list = &p->freed[o->room];
    ((Freed *) o)->next = *list;
    *list = (Freed *) o;
}

void *i_grow(void *object, size_t size) {
    Object *o = object;
    if (size <= i_room(o)) return o;
    if (o->room > I_STEPS) {
        uint16_t step = step_of(&size);
        o = check(realloc(o, size));
        o->room = step;
        return o;
    }
    Object *more = i_new(o->kind, size);
    uint16_t room = more->room;
    memcpy(more, o, i_room(o));
    more->room = room;
    give(i_here()->processor, o);
    return more;
}

// The references that an object has.
static I *parts_of(Object *o, int64_t *count) {
    switch (o->kind) {
    case I_ARRAY:
        *count = ((Array *) o)->length;
        return ((Array *) o)->items;
    case I_SET:
        *count = ((Set *) o)->shape->count;
        return ((Set *) o)->fields;
    case I_FUNCTION:
        *count = ((Function *) o)->code->captured;
        return ((Function *) o)->captured;
    case I_CELL:
        *count = 1;
        return &((Cell *) o)->value;
    default:
        *count = 0;
        return 0;
    }
}

bool i_is_last(Object *o) {
    if (__atomic_load_n(&o->count, __ATOMIC_ACQUIRE) != -2) return false;
    I_STORE(o->count, 1);
    return true;
}

bool i_can_change(I items, I value) {
    int32_t n = __atomic_load_n(&i_object(items)->count, __ATOMIC_ACQUIRE);
    if (n == -2) i_share(value);
    return n == 1 || n == -2;
}

// Gives up a reference, and says whether it was the last one. What other tasks have done with a shared object happens
// before it is freed.
static inline bool lose(Processor *p, Object *o) {
    int32_t n = I_LOAD(o->count);
    if (n > 0) {
        I_STORE(o->count, n - 1);
        return n == 1;
    }
    if (n == -1 || __atomic_fetch_add(&o->count, 1, __ATOMIC_ACQ_REL) != -2) return false;
    if (o->room <= I_STEPS && ++p->foreign[o->room] == HANDFUL) hand_over(p, o->room);
    return true;
}

// The objects that are dead, but whose parts have not been dropped, are a list, which is linked in the place of the first
// part of each. That part is dropped when its object comes into the list.
static void bury(Processor *p, Object *o) {
    for (;;) {
        int64_t count;
        I *parts = parts_of(o, &count);
        if (count == 0) {
            void *pointer = 0;
            void (*close)(void *) = 0;
            if (o->kind == I_HOST) {
                pointer = ((Host *) o)->pointer;
                close = ((Host *) o)->close;
            }
            give(p, o);
            if (close) close(pointer);
            return;
        }
        I first = parts[0];
        parts[0] = (I) p->dead;
        p->dead = o;
        if (i_is_small(first) || !lose(p, i_object(first))) return;
        o = i_object(first);
    }
}

void i_drop_last(Object *last) {
    Processor *p = i_here()->processor;
    if (!lose(p, last)) return;
    // What a host object closes can free other objects. They wait in the same list.
    bury(p, last);
    if (p->frees) return;
    p->frees = true;
    while (p->dead) {
        Object *o = p->dead;
        int64_t count;
        I *parts = parts_of(o, &count);
        p->dead = (Object *) parts[0];
        for (int64_t i = 1; i < count; i++) {
            // An array of integers is the same as no parts.
            while (i + 4 < count && i_is_small(parts[i] & parts[i + 1] & parts[i + 2] & parts[i + 3])) i += 4;
            if (!i_is_small(parts[i]) && lose(p, i_object(parts[i]))) bury(p, i_object(parts[i]));
        }
        give(p, o);
    }
    p->frees = false;
}

void i_drop_cold(I value) { i_drop(value); }

I i_big(int64_t value) {
    Integer *integer = i_new(I_INTEGER, sizeof(Integer));
    integer->value = value;
    return (I) integer;
}

// Immutable values cannot form a cycle by themselves. A reference stored in a
// cell can point back to it through any number of closures, sets and arrays. Walk
// just this subgraph when the number of surviving cells grows and at shutdown.
// A few cells can lead to all the data of a program. So a walk also has to wait
// for one new cell for each 32 objects that the last one found.
//
// The cells of one stack refer to shared objects, but no shared object refers to them. So a walk over them ends there, and
// needs no other processor. A walk over the cells that several tasks can reach stops all processors. While it runs, the
// count of a shared object is positive as well.
enum { SHARED = 1 << 5, VISITED = 1 << 6, LIVE = 1 << 7 };

typedef struct {
    Object **items;
    size_t length, capacity;
} Objects;

static void append(Objects *work, Object *object) {
    if (work->length == work->capacity) {
        work->capacity = work->capacity ? work->capacity * 2 : 64;
        work->items = check(realloc(work->items, work->capacity * sizeof(Object *)));
    }
    work->items[work->length++] = object;
}

static void mark(Objects *work, Object *object, uint8_t flag) {
    if (object->flags & flag) return;
    object->flags |= flag;
    if (object->count < -1) {
        object->count = -1 - object->count;
        object->flags |= SHARED;
    }
    append(work, object);
}

static void trace(Objects *objects, uint8_t flag, bool shared) {
    for (size_t i = 0; i < objects->length; i++) {
        int64_t count;
        I *parts = parts_of(objects->items[i], &count);
        for (int64_t j = 0; j < count; j++) {
            I part = parts[j];
            if (!part || i_is_small(part)) continue;
            Object *o = i_object(part);
            int32_t references = I_LOAD(o->count);
            if (o->kind < I_ARRAY || o->kind > I_CELL || references == -1 || (references < 0 && !shared)) continue;
            mark(objects, o, flag);
            if (flag == VISITED) o->count--;
        }
    }
}

static void collect_cells(Cells *cells) {
    Objects all = {0}, roots = {0};
    bool shared = cells == &common, stops = shared && i_several;
    if (stops) i_stop();
    for (Cell *cell = cells->first; cell; cell = cell->next) mark(&all, &cell->object, VISITED);

    // Temporarily subtract internal edges. Any remaining reference is a root,
    // including every reference owned by a suspended task or a host object.
    trace(&all, VISITED, shared);
    for (size_t i = 0; i < all.length; i++)
        if (all.items[i]->count > 0) mark(&roots, all.items[i], LIVE);
    trace(&roots, LIVE, shared);
    free(roots.items);

    // Restore every count before dropping anything. Pin the dead cells so that
    // releasing one cycle cannot free another cell still in the work list.
    size_t garbage = 0;
    for (size_t i = 0; i < all.length; i++) {
        Object *o = all.items[i];
        int64_t count;
        I *parts = parts_of(o, &count);
        for (int64_t j = 0; j < count; j++) {
            I part = parts[j];
            if (!part || i_is_small(part)) continue;
            Object *child = i_object(part);
            if (child->kind >= I_ARRAY && child->kind <= I_CELL && child->flags & VISITED) child->count++;
        }
    }
    for (size_t i = 0; i < all.length; i++) {
        Object *o = all.items[i];
        if (o->kind == I_CELL && !(o->flags & LIVE)) {
            o->count++;
            all.items[garbage++] = o;
        }
        if (o->flags & SHARED) o->count = -1 - o->count;
        o->flags &= ~(SHARED | VISITED | LIVE);
    }
    I_STORE(cells->threshold, SIZE_MAX);
    if (stops) i_go_on();
    for (size_t i = 0; i < garbage; i++) {
        Cell *cell = (Cell *) all.items[i];
        I previous = cell->value;
        cell->value = i_unit;
        i_drop(previous);
        i_drop((I) cell);
    }
    size_t found = all.length;
    free(all.items);
    I_STORE(cells->threshold, 256 + I_LOAD(cells->count) * 2 + found / 32);
}

static void share_cell(Cell *cell) {
    if (!i_several) return;
    unlink_cell(cells_here(), cell);
    cell->object.flags |= I_COMMON;
    pthread_mutex_lock(&together);
    link_cell(&common, cell);
    pthread_mutex_unlock(&together);
}

void i_share(I v) {
    if (i_is_small(v) || I_LOAD(i_object(v)->count) <= 0) return;
    Objects work = {0};
    i_object(v)->count = -1 - i_object(v)->count;
    for (Object *o = i_object(v); o; o = work.length ? work.items[--work.length] : NULL) {
        if (o->kind == I_CELL) share_cell((Cell *) o);
        int64_t count;
        I *parts = parts_of(o, &count);
        for (int64_t i = 0; i < count; i++) {
            if (!parts[i] || i_is_small(parts[i]) || I_LOAD(i_object(parts[i])->count) <= 0) continue;
            i_object(parts[i])->count = -1 - i_object(parts[i])->count;
            append(&work, i_object(parts[i]));
        }
    }
    free(work.items);
}

I i_cell(I value) {
    Cells *cells = cells_here();
    if (cells->count >= cells->threshold) collect_cells(cells);
    if (i_several && I_UNLIKELY(I_LOAD(common.count) >= I_LOAD(common.threshold))) collect_cells(&common);
    Cell *cell = i_new(I_CELL, sizeof(Cell));
    link_cell(cells, cell);
    cell->value = value;
    cell->owner = NULL;
    cell->world = 0;
    cell->waiting = (Waiters) {0};
    return (I) cell;
}

// When a stack ends, nothing but cycles should still have its cells. If something else does, several tasks can reach it.
void i_end_cells(void) {
    Cells *cells = &i_here()->cells;
    if (!cells->first) return;
    collect_cells(cells);
    while (cells->first) i_share((I) cells->first);
}

I i_host(void *pointer, void (*close)(void *)) {
    Host *host = i_new(I_HOST, sizeof(Host));
    host->pointer = pointer;
    host->close = close;
    return (I) host;
}

// ---- Shapes ----

const Shape i_unit_shape = {.name = "", .empty = i_unit};
const Shape i_true_shape = {.constructor = 1, .name = "#True", .empty = i_true};
const Shape i_false_shape = {.constructor = 2, .name = "#False", .empty = i_false};
const Set i_unit_set = {{.count = -1, .kind = I_SET}, &i_unit_shape};
const Set i_true_set = {{.count = -1, .kind = I_SET}, &i_true_shape};
const Set i_false_set = {{.count = -1, .kind = I_SET}, &i_false_shape};

static void keep_forever(I v) {
    if (i_object(v)->count == -1) return;
    I_STORE(i_object(v)->count, -1);
    i_here()->processor->live--;
}

static uint64_t text_hash(const String *text) {
    uint64_t hash = 0xCBF29CE484222325u;
    for (int64_t i = 0; i < text->length; i++) hash = (hash ^ text->units[i]) * 0x100000001B3u;
    return hash;
}

_Static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__,
               "'units_order' takes the unit in the lowest bits for the first.");

// The order of four units each. A branch for each unit would often be predicted wrong.
static inline int units_order(const uint16_t *a, const uint16_t *b) {
    uint64_t x, y;
    memcpy(&x, a, sizeof x);
    memcpy(&y, b, sizeof y);
    if (x == y) return 0;
    int at = __builtin_ctzll(x ^ y) & ~15;
    return (uint16_t) (x >> at) < (uint16_t) (y >> at) ? -1 : 1;
}

static int text_order(const String *a, const String *b) {
    int64_t shorter = a->length < b->length ? a->length : b->length;
    int order = 0;
    if (shorter >= 4) {
        for (int64_t i = 0; !order && i + 4 < shorter; i += 4) order = units_order(a->units + i, b->units + i);
        if (!order) order = units_order(a->units + shorter - 4, b->units + shorter - 4);
    } else {
        for (int64_t i = 0; !order && i < shorter; i++)
            order = (a->units[i] > b->units[i]) - (a->units[i] < b->units[i]);
    }
    return order ? order : (a->length > b->length) - (a->length < b->length);
}

enum { PLACES = 1 << 12 };

// Each label is one String, so that equal labels have the same address.
typedef struct Label {
    I text;
    struct Label *next;
} Label;

// Tasks look for labels and shapes at any time. Only what adds one needs the lock. It makes the entry first, and then the
// place that leads to it.
static pthread_mutex_t naming = PTHREAD_MUTEX_INITIALIZER;
#define FIRST(place) __atomic_load_n(&(place), __ATOMIC_ACQUIRE)
#define PREPEND(place, entry) __atomic_store_n(&(place), entry, __ATOMIC_RELEASE)

static Label *labels[PLACES];

static I find_label(Label *l, I text) {
    for (; l; l = l->next)
        if (l->text == text || text_order((String *) l->text, (String *) text) == 0) return l->text;
    return 0;
}

// The String that stands for all labels with this text, which it takes.
static I label_of(I text) {
    int low = 0, high = i_label_count;
    while (low < high) {
        int mid = low + (high - low) / 2;
        I label = i_labels[mid];
        int n = text == label ? 0 : text_order((String *) text, (String *) label);
        if (!n) {
            i_drop(text);
            return label;
        }
        if (n < 0)
            high = mid;
        else
            low = mid + 1;
    }
    Label **place = &labels[text_hash((String *) text) % PLACES];
    I known = find_label(FIRST(*place), text);
    if (!known) {
        pthread_mutex_lock(&naming);
        known = find_label(*place, text);
        if (!known) {
            // Other tasks can count the references to a shared string at this moment.
            if (I_LOAD(i_object(text)->count) < -1) {
                I copy = i_append(i_string(0), ((String *) text)->units, ((String *) text)->length);
                i_drop(text);
                text = copy;
            }
            keep_forever(text);
            Label *label = check(malloc(sizeof(Label)));
            *label = (Label) {text, *place};
            PREPEND(*place, label);
        }
        pthread_mutex_unlock(&naming);
        if (!known) return text;
    }
    i_drop(text);
    return known;
}

static Shape *shapes[PLACES];

// The order used by shape_order in the compiler. The names on a
// declared shape have already been interned by the compiler.
static int compare_shape(const Shape *a, int32_t constructor, int32_t positions, int32_t count, const I *label) {
    if (a->constructor != constructor) return a->constructor - constructor;
    if (a->positions != positions) return a->positions - positions;
    if (a->count != positions + count) return a->count - (positions + count);
    for (int32_t i = 0; i < count; i++) {
        if (a->labels[i] == label[i]) continue;
        int n = text_order((String *) a->labels[i], (String *) label[i]);
        if (n) return n;
    }
    return 0;
}

static Shape *find_shape(Shape *s, int32_t constructor, int32_t positions, int32_t count, const I *label) {
    for (; s; s = s->next)
        if (s->constructor == constructor && s->positions == positions && s->count == positions + count &&
            (count == 0 || memcmp(s->labels, label, sizeof(I) * (size_t) count) == 0))
            return s;
    return NULL;
}

// Makes a shape that no table has. 'known' is one of the program with the same constructor, or NULL.
static Shape *make_shape(const Shape *known, int32_t constructor, const char *name, int32_t positions, int32_t count,
                         const I *label) {
    // A C function can supply the name of a constructor.
    for (int i = 0; constructor && !known && i < PLACES; i++)
        for (Shape *s = shapes[i]; s && !known; s = s->next)
            if (s->constructor == constructor) known = s;
    if (known && *I_LOAD(known->name)) name = I_LOAD(known->name);
    size_t size = sizeof(I) * (size_t) count;
    Shape *shape = check(calloc(1, sizeof(Shape) + size));
    I *copy = (I *) (shape + 1);
    if (count) memcpy(copy, label, size);
    *shape = (Shape) {
        .constructor = constructor,
        .positions = positions,
        .count = positions + count,
        .labels = copy,
        .name = constructor && name ? name : "",
        .source = known ? known->source : 0,
    };
    if (shape->count == 0) {
        Set *empty = check(calloc(1, sizeof(Set)));
        *empty = (Set) {{.count = -1, .kind = I_SET}, shape};
        shape->empty = (I) empty;
    }
    return shape;
}

// The shape with these keys. 'label' has what 'label_of' gives.
static const Shape *shape_of(int32_t constructor, const char *name, int32_t positions, int32_t count, const I *label) {
    if (positions + count == 0 && constructor <= 2)
        return constructor == 0 ? &i_unit_shape : constructor == 1 ? &i_true_shape : &i_false_shape;
    int low = 0, high = i_shape_count;
    const Shape *known = NULL;
    while (low < high) {
        int mid = low + (high - low) / 2;
        const Shape *s = i_shapes[mid];
        int n = compare_shape(s, constructor, positions, count, label);
        if (!n) return s;
        if (constructor && s->constructor == constructor) known = s;
        if (n > 0)
            high = mid;
        else
            low = mid + 1;
    }
    uint64_t hash = (uint64_t) constructor * 31 + (uint64_t) positions;
    for (int32_t i = 0; i < count; i++) hash = (hash ^ label[i]) * 0x9E3779B97F4A7C15u;
    Shape **place = &shapes[(hash ^ hash >> 32) % PLACES];
    Shape *shape = find_shape(FIRST(*place), constructor, positions, count, label);
    if (!shape) {
        pthread_mutex_lock(&naming);
        shape = find_shape(*place, constructor, positions, count, label);
        if (!shape) {
            shape = make_shape(known, constructor, name, positions, count, label);
            shape->next = *place;
            PREPEND(*place, shape);
        }
        pthread_mutex_unlock(&naming);
    }
    if (constructor && name && !*I_LOAD(shape->name)) I_STORE(shape->name, name);
    return shape;
}

const Shape *i_shape(int32_t constructor, const char *name, int32_t positions, int32_t count, const I *label) {
    if (!count) return shape_of(constructor, name, positions, 0, NULL);
    I *own = check(malloc(sizeof(I) * (size_t) count));
    for (int32_t i = 0; i < count; i++) own[i] = label_of(label[i]);
    const Shape *shape = shape_of(constructor, name, positions, count, own);
    free(own);
    return shape;
}

// The shape of a plain set of positions.
static const Shape *shape_of_positions(int64_t count) {
    static const Shape *known[16];
    if (count >= 16) return shape_of(0, NULL, (int32_t) count, 0, NULL);
    const Shape *shape = FIRST(known[count]);
    if (!shape) PREPEND(known[count], shape = shape_of(0, NULL, (int32_t) count, 0, NULL));
    return shape;
}

// ---- Services ----

static Services *copy_of(Services *s) {
    if (!s || I_LOAD(s->object.count) == -1) return s;
    int count = (int) ((Array *) s)->length;
    Services *copy = (Services *) i_array(count, count);
    for (int i = 0; i < count; i++) copy->items[i] = i_keep(i_shared(s->items[i]));
    return copy;
}

Services *i_copy_services(Services *s) { return i_parallel ? copy_of(s) : i_keep_services(s); }

Services *i_writable(Services *s, int count) {
    if (s && i_is_unique((I) s)) return s;
    Services *copy = (Services *) i_array(count, count);
    for (int i = 0; i < count; i++) copy->items[i] = s ? i_keep(s->items[i]) : i_unit;
    i_drop_services(s);
    return copy;
}

// The '#Fail' of a failure of type 'Never' [4.6]. Its 'raise' is never called, because there is no value to raise.
static I no_failure;

static void make_no_failure(void) {
    I raise = i_text("raise");
    no_failure = i_set(i_shape(6, "#Fail", 0, 1, &raise));
    I_FIELD(no_failure, 0) = i_unit;
    keep_forever(no_failure);
}

I i_missing(bool failure) {
    if (!failure) return i_panic("A required service is missing.");
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, make_no_failure);
    return no_failure;
}

// ---- Calls ----

I i_pack(I f, int count, const I *arguments, Services *services) {
    I set = i_set(shape_of_positions(count));
    for (int i = 0; i < count; i++) I_FIELD(set, i) = arguments[i];
    return ((Function *) f)->code->any(f, set, 0, 0, 0, services, 0);
}

static I call_bound(I self, I a, I b, I c, I d, Services *services, Sites sites) {
    I function = i_keep(I_CAPTURED(self, 0));
    I table = I_CAPTURED(self, 1);
    Services *given = table == i_unit ? NULL : (Services *) table;
    Services *own = i_several ? copy_of(given) : i_keep_services(given);
    i_drop(self);
    i_drop_services(services);
    I_TAIL((Function *) function)->code->any(function, a, 0, 0, 0, own, sites);
}

// A function that calls 'function' with the services of the caller of 'bound'. Other tasks can call it, so with several
// processors it has a table that no call uses itself.
I i_p_bound(I function, Services *services) {
    static const Code code = {NULL, call_bound, -1, 2, "bound"};
    I bound = i_function(&code);
    I_CAPTURED(bound, 0) = function;
    I_CAPTURED(bound, 1) = services ? (I) (i_several ? copy_of(services) : i_keep_services(services)) : i_unit;
    return bound;
}

// ---- Leaving ----

I i_panic_text(I message) {
    // A panic can be observed by several tasks. Give it one identity even
    // when unwinding adds different call sites for each observer.
    static uint64_t serial;
    I panic = i_array(1, 4);
    I_ITEM(panic, 0) = message;
    i_leaving = (Leaving) {I_PANICS, __atomic_add_fetch(&serial, 1, __ATOMIC_RELAXED), panic};
    return 0;
}

void i_trace(I place) {
    if (!place || i_leaving.why != I_PANICS) return;
    Array *panic = (Array *) i_leaving.value;
    if (panic->length >= 65 || (panic->length > 1 && panic->items[panic->length - 1] == place)) return;
    i_leaving.value = i_p_array_push(i_leaving.value, i_keep(place), NULL);
}

I i_panic(const char *format, ...) {
    char *text = 0;
    va_list arguments;
    va_start(arguments, format);
    int length = vasprintf(&text, format, arguments);
    va_end(arguments);
    check(length < 0 ? 0 : text);
    I message = i_text(text);
    free(text);
    return i_panic_text(message);
}

I i_p_panic(I message, Services *s) { return i_panic_text(message); }

// ---- Patterns ----

// Where a plan finds its values in the sets of one shape: the index of each, or -1 for one that the set does not have, and
// then the further positions, and then the other labels, whose shape is 'others'.
typedef struct Arrangement {
    const Shape *given, *others;
    struct Arrangement *next;
    bool taken;
    int32_t further, more;
    int32_t places[];
} Arrangement;

static Arrangement *arrange(const Plan *plan, const Shape *given) {
    const Shape *shape = plan->shape;
    Arrangement *a = check(malloc(sizeof(Arrangement) + sizeof(int32_t) * (size_t) (shape->count + given->count)));
    *a = (Arrangement) {.given = given, .taken = given->constructor == shape->constructor};
    int32_t *places = a->places, *rest = places + shape->count;
    I *other = check(malloc(sizeof(I) * (size_t) (given->count + 1)));
    int32_t *others = check(malloc(sizeof(int32_t) * (size_t) (given->count + 1)));
    for (int32_t i = 0; i < shape->count; i++) places[i] = -1;
    for (int32_t i = 0; i < given->count - given->positions; i++) {
        I label = given->labels[i];
        int32_t at = shape->positions;
        while (at < shape->count && shape->labels[at - shape->positions] != label) at++;
        for (int32_t p = 0; at == shape->count && p < shape->positions; p++)
            if (plan->names && plan->names[p] && i_equal(plan->names[p], label)) at = p;
        if (at < shape->count) {
            places[at] = given->positions + i;
        } else if (plan->further & 2) {
            other[a->more] = label;
            others[a->more++] = given->positions + i;
        } else if (!(plan->further & 4)) {
            a->taken = false;
        }
    }
    int32_t next = 0;
    for (int32_t i = 0; i < given->positions; i++) {
        while (next < shape->positions && places[next] >= 0) next++;
        if (next < shape->positions)
            places[next] = i;
        else if (plan->further & 1)
            rest[a->further++] = i;
        else if (!(plan->further & 4))
            a->taken = false;
    }
    memcpy(rest + a->further, others, sizeof(int32_t) * (size_t) a->more);
    a->others = shape_of(0, NULL, 0, a->more, other);
    for (int32_t i = 0; i < shape->count; i++)
        if (places[i] < 0 && !(plan->optional && plan->optional[i])) a->taken = false;
    free(other);
    free(others);
    return a;
}

// A plain set of the values at these places.
static I part_of(I set, const Shape *shape, const int32_t *places) {
    if (((Set *) set)->shape == shape) return i_keep(set);
    I part = i_set(shape);
    for (int32_t i = 0; i < shape->count; i++) I_FIELD(part, i) = i_keep(I_FIELD(set, places[i]));
    return part;
}

bool i_take(Plan *plan, I set, I *values) {
    if (!i_is(set, I_SET)) return false;
    const Shape *given = ((Set *) set)->shape;
    if (given == plan->shape) {
        int32_t n = given->count;
        for (int32_t i = 0; i < n; i++) values[i] = i_keep(I_FIELD(set, i));
        if (plan->further & 1) values[n++] = i_unit;
        if (plan->further & 2) values[n] = i_unit;
        return true;
    }
    // Two tasks can add the same arrangement at once. Then one of them is never found.
    Arrangement *first = FIRST(plan->known), *a = first;
    while (a && a->given != given) a = a->next;
    if (!a) {
        a = arrange(plan, given);
        a->next = first;
        while (!__atomic_compare_exchange_n(&plan->known, (void **) &a->next, a, true, __ATOMIC_RELEASE,
                                            __ATOMIC_RELAXED)) {
        }
    }
    if (!a->taken) return false;
    int32_t count = plan->shape->count;
    for (int32_t i = 0; i < count; i++) values[i] = a->places[i] < 0 ? 0 : i_keep(I_FIELD(set, a->places[i]));
    if (plan->further & 1)
        values[count++] = part_of(set, shape_of_positions(a->further), a->places + plan->shape->count);
    if (plan->further & 2) values[count] = part_of(set, a->others, a->places + plan->shape->count + a->further);
    return true;
}

// ---- Sets whose keys are known only when the program runs ----

struct Building {
    int32_t constructor, count, room, label_count, label_room;
    I *values;           // at the positions
    I *labels, *labeled; // in order, and the value at each
};

static void reserve(I **items, int32_t *room, int32_t count) {
    if (count <= *room) return;
    *room = count < 8 ? 8 : count * 2;
    *items = check(realloc(*items, sizeof(I) * (size_t) *room));
}

Building *i_start(int32_t constructor) {
    Building *b = check(calloc(1, sizeof(Building)));
    b->constructor = constructor;
    return b;
}

void i_add(Building *b, I value) {
    reserve(&b->values, &b->room, b->count + 1);
    b->values[b->count++] = value;
}

// The same as 'i_add_label' for a label that 'label_of' gives.
static void add_label(Building *b, I label, I value) {
    int32_t at = b->label_count, room = b->label_room;
    while (at > 0 && b->labels[at - 1] != label && text_order((String *) label, (String *) b->labels[at - 1]) < 0) at--;
    if (at > 0 && b->labels[at - 1] == label) {
        i_drop(b->labeled[at - 1]);
        b->labeled[at - 1] = value;
        return;
    }
    reserve(&b->labels, &room, b->label_count + 1);
    reserve(&b->labeled, &b->label_room, b->label_count + 1);
    size_t after = sizeof(I) * (size_t) (b->label_count++ - at);
    memmove(b->labels + at + 1, b->labels + at, after);
    memmove(b->labeled + at + 1, b->labeled + at, after);
    b->labels[at] = label;
    b->labeled[at] = value;
}

void i_add_label(Building *b, I label, I value) { add_label(b, label_of(label), value); }

bool i_add_all(Building *b, I value) {
    bool can = i_is(value, I_SET) || i_is(value, I_ARRAY);
    if (i_is(value, I_ARRAY)) {
        for (int64_t i = 0; i < ((Array *) value)->length; i++) i_add(b, i_keep(I_ITEM(value, i)));
    } else if (can) {
        const Shape *shape = ((Set *) value)->shape;
        for (int32_t i = 0; i < shape->positions; i++) i_add(b, i_keep(I_FIELD(value, i)));
        for (int32_t i = shape->positions; i < shape->count; i++)
            add_label(b, shape->labels[i - shape->positions], i_keep(I_FIELD(value, i)));
    }
    i_drop(value);
    return can;
}

static void end_building(Building *b) {
    free(b->values);
    free(b->labels);
    free(b->labeled);
    free(b);
}

I i_finish(Building *b) {
    I set = i_set(shape_of(b->constructor, NULL, b->count, b->label_count, b->labels));
    for (int32_t i = 0; i < b->count; i++) I_FIELD(set, i) = b->values[i];
    for (int32_t i = 0; i < b->label_count; i++) I_FIELD(set, b->count + i) = b->labeled[i];
    end_building(b);
    return set;
}

void i_abandon(Building *b) {
    for (int32_t i = 0; i < b->count; i++) i_drop(b->values[i]);
    for (int32_t i = 0; i < b->label_count; i++) i_drop(b->labeled[i]);
    end_building(b);
}

I i_p_set_labels(I set, Services *s) {
    const Shape *shape = ((Set *) set)->shape;
    int64_t count = shape->count - shape->positions;
    I result = i_array(count, count);
    if (count) memcpy(((Array *) result)->items, shape->labels, sizeof(I) * (size_t) count);
    i_drop(set);
    return result;
}

I i_p_set_values(I set, Services *s) {
    int64_t count = ((Set *) set)->shape->count;
    I result = i_array(count, count);
    for (int64_t i = 0; i < count; i++) I_ITEM(result, i) = i_keep(I_FIELD(set, i));
    i_drop(set);
    return result;
}

// ---- Values of every kind ----

// A walk through values visits what they consist of. Its levels are the sets and arrays that it is inside of, with the
// parts that it has not visited.
typedef struct {
    const I *a, *b;
    int64_t at, count;
    const Shape *shape;
    int rest; // the order if all of these parts are equal
} Level;

typedef struct {
    Level *levels;
    int64_t count, room;
    Level first[16];
} Walk;

static void begin(Walk *w) {
    w->levels = w->first;
    w->count = 0;
    w->room = 16;
}

static void end(Walk *w) {
    if (w->levels != w->first) free(w->levels);
}

static void enter(Walk *w, Level level) {
    if (w->count == w->room) {
        size_t size = sizeof(Level) * (size_t) w->room;
        Level *more = check(malloc(size * 2));
        memcpy(more, w->levels, size);
        end(w);
        w->levels = more;
        w->room *= 2;
    }
    w->levels[w->count++] = level;
}

bool i_equal(I a, I b) {
    Walk w;
    begin(&w);
    bool equal;
    for (;;) {
        if (i_is_small(a) || i_is_small(b) || i_object(a)->kind != i_object(b)->kind) {
            equal = a == b;
        } else {
            int64_t count;
            const I *parts;
            switch (i_object(a)->kind) {
            case I_INTEGER:
                equal = ((Integer *) a)->value == ((Integer *) b)->value;
                break;
            case I_FLOAT:
                equal = i_to_float(a) == i_to_float(b);
                break;
            case I_STRING:
                count = ((String *) a)->length;
                equal = count == ((String *) b)->length &&
                        memcmp(((String *) a)->units, ((String *) b)->units, sizeof(uint16_t) * (size_t) count) == 0;
                break;
            case I_BYTES:
                count = ((Bytes *) a)->length;
                equal = count == ((Bytes *) b)->length &&
                        memcmp(((Bytes *) a)->bytes, ((Bytes *) b)->bytes, (size_t) count) == 0;
                break;
            case I_SET:
            case I_ARRAY:
                parts = parts_of(i_object(a), &count);
                equal = i_object(a)->kind == I_SET ? ((Set *) a)->shape == ((Set *) b)->shape
                                                   : count == ((Array *) b)->length;
                if (equal && count) enter(&w, (Level) {.a = parts, .b = parts_of(i_object(b), &count), .count = count});
                break;
            default:
                equal = a == b;
            }
        }
        if (!equal || w.count == 0) break;
        Level *l = &w.levels[w.count - 1];
        a = l->a[l->at];
        b = l->b[l->at];
        // The last part needs nothing of the level, so that a long list needs one level.
        if (++l->at == l->count) w.count--;
    }
    end(&w);
    return equal;
}

bool i_is_data(I v) {
    Walk w;
    begin(&w);
    bool data = true;
    for (;;) {
        if (!i_is_small(v)) {
            int64_t count;
            const I *parts = parts_of(i_object(v), &count);
            data = i_object(v)->kind < I_FUNCTION;
            if (data && count) enter(&w, (Level) {.a = parts, .count = count});
        }
        if (!data || w.count == 0) break;
        Level *l = &w.levels[w.count - 1];
        v = l->a[l->at];
        if (++l->at == l->count) w.count--;
    }
    end(&w);
    return data;
}

#define ORDER(x, y) (((x) > (y)) - ((x) < (y)))

// What is not a number is before all numbers.
static int float_order(double a, double b) { return a == a && b == b ? ORDER(a, b) : (a == a) - (b == b); }

static int number_order(I a, I b) {
    bool a_floats = i_is(a, I_FLOAT), b_floats = i_is(b, I_FLOAT);
    if (!a_floats && !b_floats) return ORDER(i_to_int(a), i_to_int(b));
    int order =
        float_order(a_floats ? i_to_float(a) : (double) i_to_int(a), b_floats ? i_to_float(b) : (double) i_to_int(b));
    // An Int is not equal to a Float, so it is before one of the same value.
    return order ? order : a_floats - b_floats;
}

// '#False' orders before '#True', although '#True' is defined first.
static int32_t constructor_rank(const Shape *shape) {
    return shape->constructor == 1 ? 2 : shape->constructor == 2 ? 1 : shape->constructor;
}

static int shape_order(const Shape *a, const Shape *b) {
    if (a == b) return 0;
    int order = ORDER(constructor_rank(a), constructor_rank(b));
    if (!order) order = ORDER(a->positions, b->positions);
    int32_t a_count = a->count - a->positions, b_count = b->count - b->positions;
    for (int32_t i = 0; !order && i < a_count && i < b_count; i++)
        order = text_order((String *) a->labels[i], (String *) b->labels[i]);
    return order ? order : ORDER(a_count, b_count);
}

int i_order(I a, I b) {
    // Numbers are before texts, bytes, sets, and arrays.
    static const int rank[] = {0, 0, 1, 2, 4, 3, 4, 4, 4};
    if (i_is(a, I_STRING) && i_is(b, I_STRING)) return text_order((String *) a, (String *) b);
    Walk w;
    begin(&w);
    int order;
    for (;;) {
        int a_kind = i_is_small(a) ? I_INTEGER : i_object(a)->kind,
            b_kind = i_is_small(b) ? I_INTEGER : i_object(b)->kind;
        int64_t a_count, b_count;
        const I *a_parts, *b_parts;
        order = ORDER(rank[a_kind], rank[b_kind]);
        if (!order) {
            switch (a_kind) {
            case I_INTEGER:
            case I_FLOAT:
                order = number_order(a, b);
                break;
            case I_STRING:
                order = text_order((String *) a, (String *) b);
                break;
            case I_BYTES:
                a_count = ((Bytes *) a)->length;
                b_count = ((Bytes *) b)->length;
                order = memcmp(((Bytes *) a)->bytes, ((Bytes *) b)->bytes,
                               (size_t) (a_count < b_count ? a_count : b_count));
                order = order ? ORDER(order, 0) : ORDER(a_count, b_count);
                break;
            case I_SET:
            case I_ARRAY:
                if (a_kind != b_kind) break;
                if (a_kind == I_SET) order = shape_order(((Set *) a)->shape, ((Set *) b)->shape);
                if (order) break;
                a_parts = parts_of(i_object(a), &a_count);
                b_parts = parts_of(i_object(b), &b_count);
                enter(&w, (Level) {.a = a_parts,
                                   .b = b_parts,
                                   .count = a_count < b_count ? a_count : b_count,
                                   .rest = ORDER(a_count, b_count)});
                break;
            default:
                break;
            }
        }
        // Out of the levels whose parts are all equal.
        while (!order && w.count && w.levels[w.count - 1].at == w.levels[w.count - 1].count)
            order = w.levels[--w.count].rest;
        if (order || w.count == 0) break;
        Level *l = &w.levels[w.count - 1];
        a = l->a[l->at];
        b = l->b[l->at];
        if (++l->at == l->count && !l->rest) w.count--;
    }
    end(&w);
    return order;
}

// SplitMix64 mixes each part, so that consecutive numbers give unrelated ones.
static uint64_t mix(uint64_t hash, uint64_t part) {
    uint64_t x = hash + part;
    x = (x ^ x >> 30) * 0xBF58476D1CE4E5B9u;
    x = (x ^ x >> 27) * 0x94D049BB133111EBu;
    return x ^ x >> 31;
}

int64_t i_n_hash(I value) {
    Walk w;
    begin(&w);
    uint64_t hash = 0x9E3779B97F4A7C15u, bits;
    I v = value;
    for (;;) {
        int64_t count = 0;
        const I *parts = 0;
        switch (i_is_small(v) ? I_INTEGER : i_object(v)->kind) {
        case I_INTEGER:
            hash = mix(hash, (uint64_t) i_to_int(v));
            break;
        case I_FLOAT:
            // Zero and negative zero are equal.
            memcpy(&bits, &((Float *) v)->value, sizeof bits);
            hash = mix(hash, i_to_float(v) == 0 ? 0 : bits);
            break;
        case I_STRING:
            hash = mix(hash, text_hash((String *) v));
            break;
        case I_BYTES:
            bits = 0xCBF29CE484222325u;
            for (int64_t i = 0; i < ((Bytes *) v)->length; i++)
                bits = (bits ^ ((Bytes *) v)->bytes[i]) * 0x100000001B3u;
            hash = mix(mix(hash, bits), (uint64_t) ((Bytes *) v)->length);
            break;
        case I_SET:
        case I_ARRAY:
            parts = parts_of(i_object(v), &count);
            if (i_object(v)->kind == I_SET) {
                const Shape *shape = ((Set *) v)->shape;
                hash = mix(mix(hash, (uint64_t) shape->constructor), (uint64_t) shape->positions);
                for (int32_t i = shape->positions; i < count; i++)
                    hash = mix(hash, text_hash((String *) shape->labels[i - shape->positions]));
            } else {
                hash = mix(hash, (uint64_t) count);
            }
            if (count) enter(&w, (Level) {.a = parts, .at = count});
            break;
        default:
            hash = mix(hash, v);
        }
        if (w.count == 0) break;
        // The parts from the last to the first.
        Level *l = &w.levels[w.count - 1];
        v = l->a[--l->at];
        if (l->at == 0) w.count--;
    }
    end(&w);
    return (int64_t) hash;
}

static I show_text(I out, const String *text) {
    out = i_append_ascii(out, "\"");
    const uint16_t *units = text->units;
    int64_t written = 0;
    for (int64_t i = 0; i <= text->length; i++) {
        uint16_t c = i < text->length ? units[i] : 0;
        char escape[16] = "";
        if (i == text->length)
            escape[0] = '"';
        else if (c == '"')
            memcpy(escape, "\\\"", 3);
        else if (c == '\\')
            memcpy(escape, "\\\\", 3);
        else if (c == '\n')
            memcpy(escape, "\\n", 3);
        else if (c == '\t')
            memcpy(escape, "\\t", 3);
        else if (c == '\r')
            memcpy(escape, "\\r", 3);
        else {
            bool first = (c & 0xFC00) == 0xD800 && i + 1 < text->length && (units[i + 1] & 0xFC00) == 0xDC00;
            bool second = (c & 0xFC00) == 0xDC00 && i > 0 && (units[i - 1] & 0xFC00) == 0xD800;
            bool alone = (c & 0xF800) == 0xD800 && !first && !second;
            if (c >= 0x20 && (c < 0x7F || c > 0x9F) && !alone) continue;
            snprintf(escape, sizeof escape, "\\u{%x}", c);
        }
        out = i_append_ascii(i_append(out, units + written, i - written), escape);
        written = i + 1;
    }
    return out;
}

static I show_integer(I out, int64_t n) {
    uint16_t text[20]; // the longest one is that of INT64_MIN
    int at = 20;
    uint64_t rest = n < 0 ? 0 - (uint64_t) n : (uint64_t) n;
    do text[--at] = (uint16_t) ('0' + rest % 10);
    while (rest /= 10);
    if (n < 0) text[--at] = '-';
    return i_append(out, text + at, 20 - at);
}

I i_p_show(I value, Services *s) {
    Walk w;
    begin(&w);
    I out = i_string(0), v = value;
    char text[48];
    for (;;) {
        int64_t count = 0;
        const I *parts = 0;
        const Shape *shape = 0;
        switch (i_is_small(v) ? I_INTEGER : i_object(v)->kind) {
        case I_INTEGER:
            out = show_integer(out, i_to_int(v));
            break;
        case I_FLOAT:
            i_float_text(i_to_float(v), text);
            out = i_append_ascii(out, text);
            break;
        case I_STRING:
            out = show_text(out, (String *) v);
            break;
        case I_BYTES:
            out = i_append_ascii(out, "bytes.from_array(arrays.of(");
            for (int64_t i = 0; i < ((Bytes *) v)->length; i++) {
                if (i) out = i_append_ascii(out, ", ");
                out = show_integer(out, ((Bytes *) v)->bytes[i]);
            }
            out = i_append_ascii(out, "))");
            break;
        case I_SET:
            shape = ((Set *) v)->shape; // fallthrough
            if (shape->source) {
                I source = i_apply1(i_keep(shape->source), i_keep(v), 0);
                if (!source) {
                    end(&w);
                    i_drop(out);
                    i_drop(value);
                    return 0;
                }
                out = i_append(out, ((String *) source)->units, ((String *) source)->length);
                i_drop(source);
                break;
            }
            __attribute__((fallthrough));
        case I_ARRAY:
            parts = parts_of(i_object(v), &count);
            out = i_append_ascii(i_append_ascii(out, shape ? shape->name : "arrays.of"), "(");
            enter(&w, (Level) {.a = parts, .count = count, .shape = shape});
            break;
        case I_FUNCTION:
            out = i_append_ascii(out, "<function>");
            break;
        default:
            out = i_append_ascii(out, "<object>");
        }
        while (w.count && w.levels[w.count - 1].at == w.levels[w.count - 1].count) {
            out = i_append_ascii(out, ")");
            w.count--;
        }
        if (w.count == 0) break;
        Level *l = &w.levels[w.count - 1];
        if (l->at > 0) out = i_append_ascii(out, ", ");
        if (l->shape && l->at >= l->shape->positions) {
            const String *label = (String *) l->shape->labels[l->at - l->shape->positions];
            out = i_append_ascii(i_append(out, label->units, label->length), " = ");
        }
        v = l->a[l->at++];
    }
    end(&w);
    i_drop(value);
    return out;
}

// ---- The program ----

int i_argc;
char **i_argv;

// 'scheduler.c' runs the program as a task, together with those that it starts.
I i_main_task(I (*start)(void));

void i_report(I panic) {
    Array *lines = (Array *) panic;
    for (int64_t i = 0; i < lines->length; ++i) {
        I text = i_p_utf8_encode(i_keep(lines->items[i]), 0);
        fputs(i ? "    at " : "Unhandled error: ", stderr);
        fwrite(((Bytes *) text)->bytes, 1, (size_t) ((Bytes *) text)->length, stderr);
        fputc('\n', stderr);
        i_drop(text);
    }
}

Processor i_processors[I_PROCESSORS];

uint64_t i_allocated(void) {
    uint64_t allocated = 0;
    for (int i = 0; i < I_PROCESSORS; i++) allocated += I_LOAD(i_processors[i].allocated);
    return allocated;
}

int64_t i_live(void) {
    int64_t live = 0;
    for (int i = 0; i < I_PROCESSORS; i++) live += I_LOAD(i_processors[i].live);
    return live;
}

bool i_parallel, i_alone;
static I *globals;
static int global_count;

void i_begin_parallel(void) {
    if (!i_several || i_parallel) return;
    i_parallel = true;
    for (int i = 0; i < global_count; i++)
        if (globals[i]) i_share(globals[i]);
}

static int processors(void) {
    const char *wanted = getenv("I_PROCESSORS");
    long n = wanted ? strtol(wanted, NULL, 10) : 0;
#ifdef __linux__
    cpu_set_t set;
    if (n < 1 && !sched_getaffinity(0, sizeof set, &set)) n = CPU_COUNT(&set);
#endif
    if (n < 1) n = sysconf(_SC_NPROCESSORS_ONLN);
    return n < 1 ? 1 : n > I_PROCESSORS ? I_PROCESSORS : (int) n;
}

typedef struct {
    I (*start)(void);
    I *globals;
    int count, status;
} Run;

static void run(void *argument) {
    Run *r = argument;
    int status = 0;
    I result = i_main_task(r->start);
    if (result) {
        if (i_is_small(result) || i_is(result, I_INTEGER)) status = (int) i_to_int(result);
        i_drop(result);
    } else {
        status = 134;
        if (i_leaving.why == I_PANICS)
            i_report(i_leaving.value);
        else
            fputs("Unhandled error: The program was left without a result.\n", stderr);
        if (i_leaving.value) i_drop(i_leaving.value);
    }
    i_clear(r->globals, r->count);
    collect_cells(&common);
    const char *leaks = getenv("I_LEAKS");
    if (leaks && strcmp(leaks, "1") == 0) {
        fprintf(stderr, "leaks: %lld\n", (long long) i_live());
        if (i_live()) status = 99;
    }
    r->status = status;
}

int i_run(int argc, char **argv, I (*start)(void), I *values, int count) {
    i_argc = argc;
    i_argv = argv;
    globals = values;
    global_count = count;
    int n = i_alone ? 1 : processors();
    i_several = n > 1;
    i_limit_processors(n);
    Run r = {start, values, count, 0};
    i_enter(i_processors, run, &r);
    return r.status;
}
