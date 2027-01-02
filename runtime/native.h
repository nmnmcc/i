// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#ifndef I_NATIVE_H
#define I_NATIVE_H
#include "i.h"
#include <errno.h>
#include <math.h>
#include <stdio.h>

// A task can go on in another thread after it has waited. So its C code must not keep the address of 'errno', which the
// headers of the system allow.
int *i_errno(void);
#undef errno
#define errno (*i_errno())

extern bool i_testing;
// Whether the program uses one processor: a compile-time call, which shares state with the compiler.
extern bool i_alone;

typedef struct {
    I file;
    int line;
    bool hit;
} Coverage;

extern Coverage *i_coverage;

// The third constructor in compiler/foundation.i, after #True and #False.
enum { I_SYNTAX = 3 };

I i_compiler_input(void);
I i_write_expansion(I value);
I i_located(I syntax, int line, int column);
I i_read_stream(FILE *stream);

typedef struct Fiber Fiber;
I i_context(void);
void i_begin_parallel(void);    // before there is a second stack
void i_limit_processors(int n); // at the start of the program
void i_stop(void);              // stops all other processors, where no value is half changed
void i_go_on(void);
void i_end_cells(void);                                                    // when a stack has ended
void i_enter(Processor *processor, void (*start)(void *), void *argument); // runs it on a stack of i
Fiber *i_fiber(void (*start)(void *), void *argument, I context);
void i_suspend(void);
bool i_resume(Fiber *fiber);
void i_free_fiber(Fiber *fiber);
bool i_on_stack(Fiber *fiber);
void i_trim_stacks(void);

char *i_c_string(I value);
I i_optional(I value);
I i_decode(const uint8_t *bytes, size_t length);
I i_p_utf8_encode(I text, Services *services);
I i_p_show(I value, Services *services);
I i_p_bound(I function, Services *services);
I i_p_set_values(I set, Services *services);
I i_p_set_labels(I set, Services *services);

// Keeps the slots of a long function in memory. Each place where a function can fail leads to code that releases all slots.
// If they were in registers, the C compiler would merge each of them there, for each of these places.
#define I_IN_MEMORY(slots) __asm__ volatile("" : : "r"(slots) : "memory")

// Not every path through a function looks at each number that it has.
#define I_UNUSED __attribute__((unused))

// These two have to be a part of their caller. Otherwise all its slots would be in memory instead of registers.
__attribute__((always_inline)) static inline I i_move(I *slot) {
    I result = *slot;
    *slot = 0;
    return result;
}

__attribute__((always_inline)) static inline void i_release(I *slot) {
    if (*slot) i_drop(i_move(slot));
}

// A new record, in the memory of one that 'i_emptied' has returned, if there is one.
static inline I i_renew(I before, const Shape *shape) {
    if (!before) return i_set(shape);
    ((Set *) before)->shape = shape;
    return before;
}

// Releases what is in a record that nothing else has, and returns its memory if it has this many fields, or 0.
static inline I i_emptied(I record, int count) {
    Set *set = (Set *) record;
    if (I_UNLIKELY(set->shape->count != count)) {
        i_drop(record);
        return 0;
    }
    for (int k = 0; k < count; k++) {
        I value = set->fields[k];
        set->fields[k] = I_SMALL(0);
        i_drop(value);
    }
    return record;
}

// The way out of a function that fails releases each slot that can have a value. It is rare, so the release is not inline.

static inline void i_abandoned(I value) {
    if (value) i_drop_cold(value);
}

static inline void i_clear(I slots[], int count) {
    for (int n = count; n > 0; n--)
        if (slots[n - 1]) i_drop(slots[n - 1]);
}

static inline I i_call(I f, I args, Services *s) {
    if (!i_is(f, I_FUNCTION)) {
        i_drop(f);
        i_drop(args);
        i_drop_services(s);
        return i_panic("Expected a function.");
    }
    return ((Function *) f)->code->any(f, args, 0, 0, 0, s, 0);
}

// ---- Primitives with plain values ----

// A function whose name starts with 'i_n_' takes and returns numbers and Booleans themselves, and borrows its other
// arguments. The ones that are called most are written here, so that the C compiler can put them where they are called.

I i_no_index(int64_t index, const char *function); // panics, and returns no value
int64_t i_no_places(int64_t places, const char *function);

// An array has no empty place, so the caller needs no test for one.
static inline I i_present(I item) {
    if (!item) __builtin_unreachable();
    return item;
}

#define I_SEQUENCE(TYPE, LENGTH, AT, FUNCTION, RESULT, ITEM)                                                           \
    static inline int64_t i_n_##LENGTH(I items) { return ((TYPE *) items)->length; }                                   \
    static inline RESULT i_n_##AT(I items, int64_t index) {                                                            \
        TYPE *from = (TYPE *) items;                                                                                   \
        if (I_UNLIKELY((uint64_t) index >= (uint64_t) from->length)) return (RESULT) i_no_index(index, FUNCTION);      \
        return ITEM;                                                                                                   \
    }
I_SEQUENCE(String, string_length, string_code, "strings.code_at", int64_t, from->units[index])
I_SEQUENCE(Bytes, bytes_length, bytes_at, "bytes.at", int64_t, from->bytes[index])
I_SEQUENCE(Array, array_length, array_at, "arrays.at", I, i_present(from->items[index]))
#undef I_SEQUENCE

int64_t i_n_hash(I value);

static inline int64_t i_n_order(I a, I b) {
    if (I_LIKELY(a & b & 1)) return ((int64_t) a > (int64_t) b) - ((int64_t) a < (int64_t) b);
    return i_order(a, b);
}

static inline int64_t i_n_bit_and(int64_t a, int64_t b) { return a & b; }

static inline int64_t i_n_bit_or(int64_t a, int64_t b) { return a | b; }

static inline int64_t i_n_bit_xor(int64_t a, int64_t b) { return a ^ b; }

static inline int64_t i_n_bit_not(int64_t a) { return ~a; }

static inline int64_t i_n_wrapping_add(int64_t a, int64_t b) { return (int64_t) ((uint64_t) a + (uint64_t) b); }

static inline int64_t i_n_wrapping_multiply(int64_t a, int64_t b) { return (int64_t) ((uint64_t) a * (uint64_t) b); }

static inline int64_t i_n_shift_left(int64_t a, int64_t places) {
    return I_LIKELY((uint64_t) places < 64) ? (int64_t) ((uint64_t) a << places) : i_no_places(places, "shift_left");
}

static inline int64_t i_n_shift_right(int64_t a, int64_t places) {
    return I_LIKELY((uint64_t) places < 64) ? (int64_t) ((uint64_t) a >> places) : i_no_places(places, "shift_right");
}

static inline double i_n_to_float(int64_t a) { return (double) a; }

int64_t i_n_truncate(double x);

static inline int64_t i_n_float_bits(double x) { return i_raw_int(i_word_float(x)); }

static inline double i_n_from_bits(int64_t bits) { return i_raw_float(i_word_int(bits)); }

#define I_MATH(NAME, TYPE, RESULT)                                                                                     \
    static inline TYPE i_n_##NAME(double x) { return RESULT; }
I_MATH(abs_float, double, fabs(x))
I_MATH(sqrt, double, sqrt(x))
I_MATH(exp, double, exp(x))
I_MATH(log, double, log(x))
I_MATH(log2, double, log2(x))
I_MATH(log10, double, log10(x))
I_MATH(sin, double, sin(x))
I_MATH(cos, double, cos(x))
I_MATH(tan, double, tan(x))
I_MATH(asin, double, asin(x))
I_MATH(acos, double, acos(x))
I_MATH(atan, double, atan(x))
I_MATH(floor, double, floor(x))
I_MATH(ceil, double, ceil(x))
I_MATH(round, double, nearbyint(x))
I_MATH(is_nan, bool, isnan(x))
I_MATH(is_infinite, bool, isinf(x))
#undef I_MATH

static inline double i_n_pow_float(double x, double y) { return pow(x, y); }

static inline double i_n_atan2(double y, double x) { return atan2(y, x); }

static inline double i_n_min_float(double x, double y) { return isnan(x) || isnan(y) ? NAN : fmin(x, y); }

static inline double i_n_max_float(double x, double y) { return isnan(x) || isnan(y) ? NAN : fmax(x, y); }

static inline I i_get(I value, int index, I label) {
    I found = 0;
    if (i_is(value, I_SET)) {
        const Shape *shape = ((Set *) value)->shape;
        if (label) {
            for (int j = shape->positions; j < shape->count; ++j)
                if (i_equal(shape->labels[j - shape->positions], label)) {
                    found = i_keep(I_FIELD(value, j));
                    break;
                }
        } else if (index >= 0 && index < shape->positions)
            found = i_keep(I_FIELD(value, index));
    }
    i_drop(value);
    return found ? found : i_panic("Missing key.");
}

static inline bool i_every(I value, bool (*test)(I)) {
    if (i_is(value, I_ARRAY)) {
        for (int64_t i = 0; i < ((Array *) value)->length; i++)
            if (!test(I_ITEM(value, i))) return false;
    } else if (i_is(value, I_SET)) {
        for (int i = 0; i < ((Set *) value)->shape->count; i++)
            if (!test(I_FIELD(value, i))) return false;
    } else
        return false;
    return true;
}

static inline bool i_matches(I value, I literal) {
    bool result = i_equal(value, literal);
    i_drop(literal);
    return result;
}

static inline I i_field(I set, int offset) {
    I result = i_keep(I_FIELD(set, offset));
    i_drop(set);
    return result;
}
#endif
