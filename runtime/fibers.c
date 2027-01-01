// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Only the thread running the scheduler may switch stacks. A new stack reserves address
// space, with an inaccessible page below it. Its pages become resident as the stack grows.
#define _XOPEN_SOURCE 700
#include "native.h"
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>
#include <ucontext.h>
#if __has_feature(address_sanitizer)
#include <sanitizer/common_interface_defs.h>
#endif
#ifdef __APPLE__
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#endif

struct Fiber {
    ucontext_t context;
    Fiber *caller;
    void *stack;
    size_t size;
    void (*start)(void *);
    void *argument;
    Leaving leaving;
    I locals;
    bool done;
#if __has_feature(address_sanitizer)
    void *saved;
    const void *bottom;
    size_t extent;
#endif
};

static Fiber main_stack;
static Fiber *running = &main_stack;

#if __has_feature(address_sanitizer)
static Fiber *leaving;

static void switched(void) { __sanitizer_finish_switch_fiber(running->saved, &leaving->bottom, &leaving->extent); }
#else
static void switched(void) {}
#endif
static void switch_to(Fiber *to) {
    Fiber *from = running;
    from->leaving = i_leaving;
    running = to;
    i_leaving = to->leaving;
#if __has_feature(address_sanitizer)
    leaving = from;
    __sanitizer_start_switch_fiber(from->done ? NULL : &from->saved, to->bottom, to->extent);
#endif
    if (swapcontext(&from->context, &to->context) < 0) abort();
    switched();
}

void i_suspend(void) { switch_to(running->caller); }

static void begin(void) {
    switched();
    running->start(running->argument);
    running->done = true;
    i_suspend();
    abort();
}

Fiber *i_fiber(void (*start)(void *), void *argument, I context) {
    Fiber *f = calloc(1, sizeof *f);
    if (!f) {
        i_drop(context);
        return NULL;
    }
    size_t page = (size_t) sysconf(_SC_PAGESIZE);
    // A debug build uses 464 bytes per call of the depth test on arm64.
    // mmap reserves the range. Only pages touched by the task cost memory.
#if __has_feature(address_sanitizer)
    // AddressSanitizer adds red zones to every frame.
    f->size = page + 512 * 1024 * 1024;
#else
    f->size = page + 96 * 1024 * 1024;
#endif
    f->stack = mmap(NULL, f->size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (f->stack == MAP_FAILED || mprotect(f->stack, page, PROT_NONE) || getcontext(&f->context)) {
        if (f->stack != MAP_FAILED) munmap(f->stack, f->size);
        i_drop(context);
        free(f);
        return NULL;
    }
    f->argument = argument;
    f->locals = context;
    f->start = start;
    f->context.uc_stack.ss_sp = (char *) f->stack + page;
    f->context.uc_stack.ss_size = f->size - page;
    f->context.uc_stack.ss_flags = 0;
#if __has_feature(address_sanitizer)
    f->bottom = f->context.uc_stack.ss_sp;
    f->extent = f->context.uc_stack.ss_size;
#endif
    f->context.uc_link = NULL;
#ifdef __APPLE__
    // Darwin clears the entire range given to makecontext. It only needs
    // the top of the downward-growing stack to install the initial frame.
    // Restore the full extent before switching to it for the first time.
    stack_t full = f->context.uc_stack;
    f->context.uc_stack.ss_size = page;
    f->context.uc_stack.ss_sp = (char *) f->stack + f->size - f->context.uc_stack.ss_size;
#endif
    makecontext(&f->context, begin, 0);
#ifdef __APPLE__
    f->context.uc_stack = full;
#endif
    return f;
}

bool i_resume(Fiber *f) {
    f->caller = running;
    switch_to(f);
    if (f->done && f->leaving.why) i_leaving = f->leaving;
    return f->done;
}

void i_free_fiber(Fiber *f) {
    munmap(f->stack, f->size);
    i_drop(f->locals);
    free(f);
}

bool i_on_stack(Fiber *fiber) {
    for (Fiber *f = running; f; f = f->caller)
        if (fiber == f) return true;
    return false;
}

// Bindings form an immutable list. A child inherits the list at the time
// it starts. Returning from a call restores the list even on a failure.
I i_context(void) { return running->locals ? i_keep(running->locals) : i_unit; }

I i_p_scoped(I initial, Services *s) { return i_cell(initial); }

I i_p_value_of(I key, Services *s) {
    I value = ((Cell *) key)->value;
    for (I entry = running->locals; entry && entry != i_unit; entry = I_FIELD(entry, 2)) {
        if (I_FIELD(entry, 0) == key) {
            value = I_FIELD(entry, 1);
            break;
        }
    }
    i_keep(value);
    i_drop(key);
    return value;
}

I i_p_run_with_value(I key, I value, I body, Services *s) {
    I entry = i_set(i_shape(0, NULL, 3, 0, NULL));
    I_FIELD(entry, 0) = key;
    I_FIELD(entry, 1) = value;
    I_FIELD(entry, 2) = running->locals;
    running->locals = entry;
    I result = i_apply0(body, i_keep_services(s));
    running->locals = i_keep(I_FIELD(entry, 2));
    i_drop(entry);
    return result;
}
