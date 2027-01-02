// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What a program of i is made of when it runs: values, how they are counted, and how functions are called. The compiler
// writes C that includes this file, and the files beside it are the rest of the runtime.
//
// THREE RULES
//
// 1. Counting. Each object has the number of references to it. Who has a reference gives it on or drops it, once.
//    A function OWNS its arguments, itself (`self`), and its services: it gives each on or drops it before it returns, or
//    before its call in tail position, so that nothing is left to do after that call. A result belongs to the caller. Data
//    never forms a cycle, because only functions can refer to themselves, and they do so through `self`.
// 2. Changing in place. An object with one reference, which the function owns, can be changed, because nobody can see it.
// 3. Leaving. A function returns 0 instead of a value when it is left by a failure, a panic, or a cancellation, which
//    `i_leaving` describes. The caller drops what it owns and returns 0 as well. Nothing jumps over a function of i.
#ifndef I_H
#define I_H

#include "float_text.h"
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// ---- Values ----

// A value is one word. If the lowest bit is 1, the others are an integer of 63 bits. Otherwise it is an address of an
// object. An integer that needs 64 bits is an object, and no other integer is one, so that equal integers that are not
// objects are equal words.
typedef uintptr_t I;

enum { I_INTEGER, I_FLOAT, I_STRING, I_BYTES, I_ARRAY, I_SET, I_FUNCTION, I_CELL, I_HOST };

// 'count' is the number of references if it is positive. Then only one task can reach the object, and its processor changes
// the count with ordinary instructions. An object that tasks share has the count -1 - n for n references, which is changed
// with atomic ones. All that a shared object refers to is shared as well. -1 itself is the count of an object that is never
// freed, such as a constant of the program. 'room' says how much memory the object has (`i_room`), and is 0 for a constant
// that the compiler writes.
typedef struct {
    int32_t count;
    uint8_t kind;
    uint8_t flags;
    uint16_t room;
} Object;

typedef struct {
    Object object;
    int64_t value;
} Integer;

typedef struct {
    Object object;
    double value;
} Float;

// The code units of UTF-16, which can hold halves of surrogate pairs that stand alone.
typedef struct {
    Object object;
    int64_t length;
    uint16_t units[];
} String;

typedef struct {
    Object object;
    int64_t length;
    uint8_t bytes[];
} Bytes;

// 'capacity' is how many items there is room for, so that adding to an array that nobody else has is cheap.
typedef struct {
    Object object;
    int64_t length;
    int64_t capacity;
    I items[];
} Array;

// What the sets with one constructor and the same keys have in common. There is one Shape for each, so that two are the
// same if their addresses are. 'constructor' is 0 for a plain set. The labels are in the order of their code units, and
// each is a String that is never freed. 'source' is the function that says what 'show' writes, or 0. 'empty' is the only set
// of a shape without keys, or 0.
typedef struct Shape {
    int32_t constructor, positions, count;
    const char *name;
    const I *labels;
    I source;
    I empty;
    struct Shape *next; // of those that the runtime finds in the same place
} Shape;

// The values at the positions, and then those at the labels.
typedef struct {
    Object object;
    const Shape *shape;
    I fields[];
} Set;

typedef Array Services;

// The low and high halves index the last two tail calls in the program's
// static source table. Keep this a scalar on ABIs with stack arguments.
typedef uint64_t Sites;

// All functions of i have this type in C, so that a call in tail position can be a jump (`I_TAIL`). Up to four arguments by
// position are passed as they are.
typedef I Entry(I self, I a, I b, I c, I d, Services *services, Sites sites);

// 'direct' takes 'arity' arguments by position, and is 0 if the function has no such entry. 'any' takes all arguments as
// one plain set in 'a', whatever its keys, and places them as Section 4.16 says.
typedef struct {
    Entry *direct, *any;
    int32_t arity, captured;
    const char *name;
} Code;

typedef struct {
    Object object;
    const Code *code;
    I captured[];
} Function;

// A variable of the library, the only thing that changes. It can be a part of a cycle, so it belongs to a scope.
typedef struct {
    struct Waiter *head, *tail;
} Waiters;

typedef struct Cell {
    Object object;
    I value;
    struct Task *owner;
    Waiters waiting;
    uint64_t world;
    struct Cell *next, **back;
} Cell;

// The flags of a cell: its call has ended, several tasks can reach it, and a processor is changing its value.
enum { I_ENDED = 1, I_COMMON = 2, I_CHANGING = 4 };

// Something of the computer, such as an open file. 'close' is called when it is freed, unless it is 0.
typedef struct {
    Object object;
    void *pointer;
    void (*close)(void *);
} Host;

#define I_TAIL __attribute__((musttail)) return
#define I_LOAD(x) __atomic_load_n(&(x), __ATOMIC_RELAXED)
#define I_STORE(x, value) __atomic_store_n(&(x), value, __ATOMIC_RELAXED)
#define I_LIKELY(x) __builtin_expect(!!(x), 1)
#define I_UNLIKELY(x) __builtin_expect(!!(x), 0)

static inline bool i_is_small(I v) { return v & 1; }

static inline Object *i_object(I v) { return (Object *) v; }

static inline bool i_is(I v, int kind) { return !i_is_small(v) && i_object(v)->kind == kind; }

// ---- Counting ----

static inline I i_keep(I v) {
    if (i_is_small(v)) return v;
    Object *o = i_object(v);
    int32_t n = I_LOAD(o->count);
    if (n > 0)
        I_STORE(o->count, n + 1);
    else if (I_UNLIKELY(n < -1))
        __atomic_fetch_sub(&o->count, 1, __ATOMIC_RELAXED);
    return v;
}

// Drops the only reference to an object of one task, or any to a shared object. If it was the last one, this frees the
// object and what only it refers to, without recursion.
void i_drop_last(Object *o);

static inline void i_drop(I v) {
    if (i_is_small(v)) return;
    Object *o = i_object(v);
    int32_t n = I_LOAD(o->count);
    if (n > 1)
        I_STORE(o->count, n - 1);
    else if (n != -1)
        i_drop_last(o);
}

__attribute__((cold)) void i_drop_cold(I v); // the same where a function fails, which is rare

bool i_is_last(Object *o); // whether a shared object has one reference. Then it belongs to this task alone again.

static inline bool i_is_unique(I v) {
    if (i_is_small(v)) return false;
    int32_t n = I_LOAD(i_object(v)->count);
    return n == 1 || (I_UNLIKELY(n == -2) && i_is_last(i_object(v)));
}

// The same for an array that is to get this value. It stays shared, so that it costs nothing to share it again.
bool i_can_change(I items, I value);

// Makes the value, and all that it refers to, ready for other tasks. The owner calls this before they can see it.
void i_share(I v);

// Whether the program has more than one processor, and whether it has more than one stack as well, so that tasks can run at
// the same time. Only then are objects shared.
extern bool i_several;
extern bool i_parallel;

// What a value has to go through on its way to another task.
static inline I i_shared(I v) {
    if (i_parallel && v) i_share(v);
    return v;
}

// ---- The processor ----

typedef struct {
    int why;
    uint64_t target;
    I value;
} Leaving;

// Memory comes in steps of 16 bytes up to 512, and in eight steps for each power of two above. The freed objects of each
// small step are in a list.
enum { I_STEPS = 32 };

typedef struct Freed {
    struct Freed *next;
} Freed;

// A lock that the running function has, and how many times.
typedef struct {
    struct Lock *lock; // see tasks.h
    int times;
} Held;

enum { I_LOCKS = 4 };

// A Processor is a thread that runs tasks, one at a time. What it has needs no lock.
typedef struct {
    int asked; // see 'i_asked'
    Freed *freed[I_STEPS + 1];
    int64_t live; // how many more objects it has made than freed, without those that are never freed
    uint64_t allocated;
    char *chunk, *chunk_end;
    Object *dead;
    bool frees;
    struct Fiber *running, *left;
    char *spares; // the regions of tasks that have ended
    size_t spare_count;
    struct Task *task;
    bool active; // see locks.c
    Held held[I_LOCKS];
    int locks;
    uint16_t foreign[I_STEPS + 1]; // how many shared objects it has freed since it last gave a list away
} __attribute__((aligned(128))) Processor;

// Each stack is in a region of this size, whose address is a multiple of it, and has a Here at its end. So the address of
// the stack leads to what belongs to the running function. That stays true when a task continues on another thread, where an
// address of a thread-local variable that C has kept would be wrong.
#if defined(__has_feature)
#if __has_feature(address_sanitizer)
#define I_REGION ((uintptr_t) 1 << 30)
#endif
#endif
#ifndef I_REGION
#define I_REGION ((uintptr_t) 1 << 27)
#endif

// The cells of a stack that no other stack can reach, or those that several can.
typedef struct {
    struct Cell *first;
    size_t count, threshold; // and how many there are when the next walk looks for cycles
} Cells;

typedef struct {
    Processor *processor;
    Leaving leaving;
    void *next; // while the region waits for another task
    Cells cells;
} __attribute__((aligned(64))) Here;

enum { I_PROCESSORS = 256 };

extern Processor i_processors[I_PROCESSORS];

static inline Here *i_here(void) {
    uintptr_t stack;
#if defined(__aarch64__)
    __asm__("mov %0, sp" : "=r"(stack));
#else
    __asm__("movq %%rsp, %0" : "=r"(stack));
#endif
    return (Here *) ((stack | (I_REGION - 1)) + 1) - 1;
}

// ---- Memory ----

int64_t i_live(void);        // how many objects there are, without those that are never freed
uint64_t i_allocated(void);  // how many bytes of objects the program has asked for
Object *i_more(size_t size); // memory that is in no list, with 'room' set

// An object with one reference, of 'size' bytes with its header, whose content the caller writes at once.
static inline void *i_new(int kind, size_t size) {
    size_t step = (size + 15) / 16;
    Processor *p = i_here()->processor;
    Object *o;
    if (I_LIKELY(step <= I_STEPS && p->freed[step])) {
        o = (Object *) p->freed[step];
        p->freed[step] = p->freed[step]->next;
        o->room = (uint16_t) step;
    } else {
        o = i_more(size);
    }
    o->count = 1;
    o->kind = (uint8_t) kind;
    o->flags = 0;
    I_STORE(p->live, p->live + 1);
    I_STORE(p->allocated, p->allocated + size);
    return o;
}

size_t i_room(const Object *o); // how many bytes the object has
void *i_grow(void *object,
             size_t size); // the object, which has one reference, with room for more bytes, maybe elsewhere

// ---- Making and reading values. What makes a value takes the references that it is given. ----

I i_big(int64_t value);

// Also usable in the initializer of a constant set.
#define I_SMALL(n) ((((I) (n)) << 1) | 1)

static inline I i_int(int64_t n) { return n >= -(1ll << 62) && n < (1ll << 62) ? I_SMALL(n) : i_big(n); }

static inline int64_t i_to_int(I v) { return i_is_small(v) ? (int64_t) v >> 1 : ((Integer *) v)->value; }

static inline I i_float(double value) {
    Float *f = i_new(I_FLOAT, sizeof(Float));
    f->value = value;
    return (I) f;
}

static inline double i_to_float(I v) { return ((Float *) v)->value; }

I i_string(int64_t length);                               // a string whose units the caller writes
I i_text(const char *utf8);                               // a string from UTF-8 that ends with 0
I i_append(I text, const uint16_t *units, int64_t count); // takes 'text', and changes it in place if nobody else has it
I i_append_ascii(I text, const char *ascii);              // the same for a text of C that has only ASCII
I i_bytes(int64_t length);                                // bytes that the caller writes
I i_array(int64_t length,
          int64_t capacity); // an array whose items the caller writes at once. It can get more capacity.

static inline I i_set(const Shape *shape) { // a set whose fields the caller writes at once
    if (I_UNLIKELY(shape->count == 0)) return shape->empty;
    Set *set = i_new(I_SET, sizeof(Set) + sizeof(I) * (size_t) shape->count);
    set->shape = shape;
    return (I) set;
}

static inline I i_function(const Code *code) { // a function whose captured values the caller writes at once
    Function *function = i_new(I_FUNCTION, sizeof(Function) + sizeof(I) * (size_t) code->captured);
    function->code = code;
    return (I) function;
}

I i_cell(I value);
I i_host(void *pointer, void (*close)(void *));

// 'labels' are Strings in order, which the runtime keeps. 'name' is that of the constructor, or "".
const Shape *i_shape(int32_t constructor, const char *name, int32_t positions, int32_t labels, const I *label);

// These are never freed. Two sets without keys and with the same constructor are one object.
// The compiler emits two sorted tables. Code with fixed keys uses
// their addresses directly. A dynamic set looks up the same addresses.
extern const int i_label_count, i_shape_count;
extern const I i_labels[];
extern const Shape *const i_shapes[];
extern const Shape i_unit_shape, i_true_shape, i_false_shape;
extern const Set i_unit_set, i_true_set, i_false_set;
#define i_unit ((I) & i_unit_set)
#define i_true ((I) & i_true_set)
#define i_false ((I) & i_false_set)

static inline I i_bool(bool b) { return b ? i_true : i_false; }

#define I_FIELD(v, n) (((Set *) (v))->fields[n])
#define I_ITEM(v, n) (((Array *) (v))->items[n])
#define I_CAPTURED(v, n) (((Function *) (v))->captured[n])

// ---- Services ----

// The compiler gives each service used by this program a slot. The table is
// shared by callers and suspended tasks. An empty slot holds the unit value,
// which cannot be a service because services are constructed values [4.14].
//
// Only one processor at a time has a table, so its count never needs atomic instructions.
static inline Services *i_keep_services(Services *s) {
    if (s && s->object.count > 0) s->object.count++;
    return s;
}

static inline void i_drop_services(Services *s) {
    if (s && s->object.count > 1)
        s->object.count--;
    else if (s && s->object.count == 1)
        i_drop_last(&s->object);
}

Services *i_copy_services(Services *s);       // for another task. It borrows the table.
Services *i_writable(Services *s, int count); // takes s, reuses it if uniquely owned

static inline void i_supply(Services *s, int slot, I value) {
    i_drop(s->items[slot]);
    s->items[slot] = value;
}

I i_missing(bool failure);

static inline I i_required(Services *s, int slot, bool failure) {
    I value = s ? s->items[slot] : i_unit;
    return I_LIKELY(value != i_unit) ? i_keep(value) : i_missing(failure);
}

// ---- Calling functions that are values. They take all that they are given, and return 0 when they are left. ----

I i_pack(I f, int count, const I *arguments, Services *services); // calls 'any' with a plain set of these positions

static inline I i_apply0(I f, Services *s) {
    const Code *code = ((Function *) f)->code;
    if (I_LIKELY(code->arity == 0 && code->direct)) return code->direct(f, 0, 0, 0, 0, s, 0);
    return i_pack(f, 0, 0, s);
}

static inline I i_apply1(I f, I a, Services *s) {
    const Code *code = ((Function *) f)->code;
    if (I_LIKELY(code->arity == 1 && code->direct)) return code->direct(f, a, 0, 0, 0, s, 0);
    return i_pack(f, 1, (I[]) {a}, s);
}

static inline I i_apply2(I f, I a, I b, Services *s) {
    const Code *code = ((Function *) f)->code;
    if (I_LIKELY(code->arity == 2 && code->direct)) return code->direct(f, a, b, 0, 0, s, 0);
    return i_pack(f, 2, (I[]) {a, b}, s);
}

static inline I i_apply3(I f, I a, I b, I c, Services *s) {
    const Code *code = ((Function *) f)->code;
    if (I_LIKELY(code->arity == 3 && code->direct)) return code->direct(f, a, b, c, 0, s, 0);
    return i_pack(f, 3, (I[]) {a, b, c}, s);
}

static inline I i_apply4(I f, I a, I b, I c, I d, Services *s) {
    const Code *code = ((Function *) f)->code;
    if (I_LIKELY(code->arity == 4 && code->direct)) return code->direct(f, a, b, c, d, s, 0);
    return i_pack(f, 4, (I[]) {a, b, c, d}, s);
}

// ---- Leaving [5.3] [5.5] [5.6] ----

// Why functions are being left. A failure has the 'catch' that it goes to and its value; a panic has its number, message and places. A task
// that is cancelled runs its cleanups, and a coroutine that nobody will resume is left without them.
enum { I_STAYS, I_FAILS, I_PANICS, I_CANCELLED, I_ABANDONED };

#define i_leaving (i_here()->leaving)

// Says that the program panics, and returns 0. The message is written as by 'printf'.
__attribute__((format(printf, 1, 2))) I i_panic(const char *format, ...);
I i_panic_text(I message); // takes the message
void i_trace(I place);     // adds a borrowed place to a panic as the function is left
void i_report(I panic);    // writes a panic to standard error, and borrows it

// ---- Waiting ----

// Set when the task that runs should let another one run, or has been cancelled. Every function that can come to call
// itself asks at its start: 'if (I_UNLIKELY(i_asked) && !i_answer()) { drop what it owns; return 0; }'.
#define i_asked I_LOAD(i_here()->processor->asked)
bool i_answer(void); // returns false if the function is to be left

// Gives the processor to other tasks while a C function waits, and yields what the function returns: 'I_BLOCKING(fsync(fd))'.
// Meanwhile the function must not use any i value. With one processor, the other tasks wait as well.
#define I_BLOCKING(call)                                                                                               \
    ({                                                                                                                 \
        Held held_ = i_begin_blocking();                                                                               \
        __typeof__(call) result_ = (call);                                                                             \
        i_end_blocking(held_);                                                                                         \
        result_;                                                                                                       \
    })
Held i_begin_blocking(void);
void i_end_blocking(Held held);

// ---- Patterns [4.16] ----

// How a pattern or the parameters of a function take sets whose keys are not exactly its own. 'names' has the name of each
// position or 0, 'optional' says for each key whether it can be missing. 'further': 1 binds the further positions, 2 binds the
// other labels, 4 ignores what is not taken.
typedef struct {
    const Shape *shape;
    const I *names;
    const bool *optional;
    int further;
    void *known; // what the runtime has found out about shapes, 0 at first
} Plan;

// Writes the value of each key of the plan to 'values', with 0 for one that is missing, and after them the set of the
// further positions if 1 is in 'further', and that of the other labels if 2 is. Each is a new reference. It borrows 'set',
// and returns false, without references, if the plan does not take the set, or if 'set' is no set at all.
bool i_take(Plan *plan, I set, I *values);

// Whether 'v' is a set with exactly this shape.
static inline bool i_has(I v, const Shape *shape) { return i_is(v, I_SET) && ((Set *) v)->shape == shape; }

// The same for a value that is a set in any case.
static inline bool i_made(I v, const Shape *shape) { return ((Set *) v)->shape == shape; }

// Builds a set from items when its keys are known only when the program runs: 'i_start', and then for each item, in order,
// one of the others, which take what they are given, and then 'i_finish'.
typedef struct Building Building;
Building *i_start(int32_t constructor);
void i_add(Building *b, I value);
void i_add_label(Building *b, I label, I value);
bool i_add_all(Building *b, I value); // '..value', a set or an array; false if it is neither
I i_finish(Building *b);
void i_abandon(Building *b); // drops what has been added

// ---- Operators and primitives ----

// A function whose type says that an argument is an integer, a floating-point number or a Boolean takes it itself, as the
// bits of a word. It returns such a result in the same way. I_LOST then says that the function may have been left, which
// `i_leaving` confirms. It is the least likely word that an instruction can compare with, and as a float it is no number.
#define I_LOST ((I) (int64_t) -2147483647)

// Not inline, and without an effect on the registers of the caller, because it almost never runs.
#if defined(__clang__) && (defined(__x86_64__) || defined(__aarch64__))
__attribute__((preserve_most))
#endif
__attribute__((noinline, cold, unused)) static bool i_left(void) {
    return i_leaving.why != I_STAYS;
}

static inline bool i_gone(I word) { return I_UNLIKELY(word == I_LOST) && i_left(); }

static inline I i_word_int(int64_t n) { return (I) n; }

static inline I i_word_bool(bool b) { return b; }

static inline I i_word_float(double n) {
    I word;
    __builtin_memcpy(&word, &n, sizeof word);
    return word;
}

// A C function with plain values has no result to spare for a failure. So its caller asks 'i_leaving' after the call. No
// failure can be pending before it, and saying so lets Clang leave out the question after a function that it has put in
// place and that cannot fail.
static inline const int *i_steady(void) {
    const int *why = &i_leaving.why;
    if (*why != I_STAYS) __builtin_unreachable();
    return why;
}

static inline bool i_fails(const int *why) { return I_UNLIKELY(*why != I_STAYS); }

static inline int64_t i_raw_int(I word) { return (int64_t) word; }

static inline bool i_raw_bool(I word) { return word; }

static inline double i_raw_float(I word) {
    double n;
    __builtin_memcpy(&n, &word, sizeof n);
    return n;
}

static inline bool i_is_int(I v) { return i_is_small(v) || i_is(v, I_INTEGER); }

static inline bool i_is_float(I v) { return i_is(v, I_FLOAT); }

static inline bool i_is_bool(I v) { return v == i_true || v == i_false; }

static inline bool i_to_bool(I v) { return v == i_true; }

static inline bool i_use_bool(I v) { return v == i_true; } // neither constant is ever freed

// Arithmetic on integers themselves. It is false if the program panics.
bool i_no_integer(int operation, int64_t a, int64_t b);
#define I_CHECKED(NAME, OPERATION, BUILTIN)                                                                            \
    static inline bool i_int_##NAME(int64_t a, int64_t b, int64_t *result) {                                           \
        return I_LIKELY(!BUILTIN(a, b, result)) || i_no_integer(OPERATION, a, b);                                      \
    }
I_CHECKED(add, 0, __builtin_add_overflow)
I_CHECKED(subtract, 1, __builtin_sub_overflow)
I_CHECKED(multiply, 2, __builtin_mul_overflow)
#undef I_CHECKED

// By 0 and by -1 are the special cases of division.
static inline bool i_int_divide(int64_t a, int64_t b, int64_t *result) {
    if (I_LIKELY((uint64_t) b + 1 > 1)) return *result = a / b, true;
    return b ? i_int_subtract(0, a, result) : i_no_integer(3, a, b);
}

static inline bool i_int_remainder(int64_t a, int64_t b, int64_t *result) {
    if (I_LIKELY((uint64_t) b + 1 > 1)) return *result = a % b, true;
    *result = 0;
    return b || i_no_integer(4, a, b);
}

// Primitives take their value arguments and borrow their services. The
// compiler selects the integer or floating-point operations at each site.
static inline int64_t i_use_int(I a) {
    int64_t n = i_to_int(a);
    i_drop(a);
    return n;
}

static inline double i_use_float(I a) {
    double n = i_to_float(a);
    i_drop(a);
    return n;
}

I i_slow_arithmetic(int operation, I a, I b); // for operands that are not both small, or a result that is not
#define I_ARITHMETIC(NAME, OPERATION, BUILTIN)                                                                         \
    static inline I i_p_##NAME(I a, I b, Services *s) {                                                                \
        int64_t r;                                                                                                     \
        if (I_LIKELY(a & b & 1) && I_LIKELY(!BUILTIN((int64_t) (a - 1), (int64_t) (b - 1), &r))) return (I) r | 1;     \
        return i_slow_arithmetic(OPERATION, a, b);                                                                     \
    }
I_ARITHMETIC(add, 0, __builtin_add_overflow)
I_ARITHMETIC(subtract, 1, __builtin_sub_overflow)
#undef I_ARITHMETIC

static inline I i_p_multiply(I a, I b, Services *s) {
    int64_t r;
    if (I_LIKELY(a & b & 1) && I_LIKELY(!__builtin_mul_overflow((int64_t) (a - 1), (int64_t) b >> 1, &r)))
        return (I) r | 1;
    return i_slow_arithmetic(2, a, b);
}

// By 0 and by -1 are the special cases of division.
static inline I i_p_divide(I a, I b, Services *s) {
    if (I_LIKELY(a & b & 1) && I_LIKELY((int64_t) b > 1 || (int64_t) b < -1))
        return i_int(((int64_t) a >> 1) / ((int64_t) b >> 1));
    return i_slow_arithmetic(3, a, b);
}

static inline I i_p_remainder(I a, I b, Services *s) {
    if (I_LIKELY(a & b & 1) && I_LIKELY((int64_t) b > 1 || (int64_t) b < -1))
        return i_int(((int64_t) a >> 1) % ((int64_t) b >> 1));
    return i_slow_arithmetic(4, a, b);
}

bool i_equal(I a, I b); // borrows both
int i_order(I a, I b);  // borrows both: -1, 0, or 1, the order of 'compare'

static inline I i_p_equal(I a, I b, Services *s) {
    bool r = a == b && i_is_small(a) ? true : i_equal(a, b);
    i_drop(a);
    i_drop(b);
    return i_bool(r);
}

static inline I i_p_not_equal(I a, I b, Services *s) {
    bool r = a == b && i_is_small(a) ? true : i_equal(a, b);
    i_drop(a);
    i_drop(b);
    return i_bool(!r);
}

I i_p_concat(I a, I b, Services *s);
I i_p_panic(I message, Services *s);
bool i_is_data(I v); // borrows

I i_no_item(I index, const char *function);

I i_push(I items, I value); // for an array that others have as well, or that has no room

static inline I i_p_array_push(I items, I value, Services *s) {
    Array *array = (Array *) items;
    if (I_UNLIKELY(I_LOAD(array->object.count) != 1 || array->length == array->capacity)) return i_push(items, value);
    array->items[array->length++] = value;
    return items;
}

// ---- What the compiler writes for a program ----

// The program calls this from 'main'. 'start' evaluates the statements and the result of the program, and 'globals' are the
// values of its definitions, which are dropped at the end. With I_LEAKS=1 in the environment, the runtime then says on
// standard error how many objects are left, 'leaks: 0', and ends with status 99 if there are any.
int i_run(int argc, char **argv, I (*start)(void), I *globals, int count);
extern int i_argc; // what 'main' has received
extern char **i_argv;

#endif
