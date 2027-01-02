// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#ifndef I_NATIVE_H
#define I_NATIVE_H
#include "i.h"
#include <errno.h>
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

static inline I i_move(I *slot) {
    I result = *slot;
    *slot = 0;
    return result;
}

static inline void i_release(I *slot) {
    if (*slot) i_drop(i_move(slot));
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
