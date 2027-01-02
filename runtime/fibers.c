// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Only the thread running the scheduler may switch stacks. A new stack reserves address
// space, with an inaccessible page below it. Its pages become resident as the stack grows.
#include "native.h"
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#if __has_feature(address_sanitizer)
#include <sanitizer/common_interface_defs.h>
#endif
#if __has_feature(thread_sanitizer)
#include <sanitizer/tsan_interface.h>
#endif

struct Fiber {
    void *top; // where the registers are while another stack runs
    Fiber *caller;
    char *stack;
    void (*start)(void *);
    void *argument;
    I locals;
    bool done;
#if __has_feature(address_sanitizer)
    void *saved;
    const void *bottom;
    size_t extent;
#endif
#if __has_feature(thread_sanitizer)
    void *known; // what the sanitizer calls it
#endif
};

// exchange stores the registers that a call preserves on the current stack and its address in 'from'. Then it takes
// those of the other stack. The functions of the system for this also enter the kernel for the signal mask, which is the
// same for all stacks.
void i_exchange(void **from, void *to) __attribute__((visibility("hidden")));

#define TEXT_(x) #x
#define TEXT(x) TEXT_(x)
#define NAME TEXT(__USER_LABEL_PREFIX__) "i_exchange"

#if defined(__aarch64__)
enum { SAVED = 20, ENTRY = 11 }; // words, and the place of the address to return to

__asm__(".text\n.globl " NAME "\n.p2align 2\n" NAME ":\n"
        "sub sp, sp, #160\n"
        "stp x19, x20, [sp]\nstp x21, x22, [sp, #16]\nstp x23, x24, [sp, #32]\nstp x25, x26, [sp, #48]\n"
        "stp x27, x28, [sp, #64]\nstp x29, x30, [sp, #80]\n"
        "stp d8, d9, [sp, #96]\nstp d10, d11, [sp, #112]\nstp d12, d13, [sp, #128]\nstp d14, d15, [sp, #144]\n"
        "mov x9, sp\nstr x9, [x0]\nmov sp, x1\n"
        "ldp x19, x20, [sp]\nldp x21, x22, [sp, #16]\nldp x23, x24, [sp, #32]\nldp x25, x26, [sp, #48]\n"
        "ldp x27, x28, [sp, #64]\nldp x29, x30, [sp, #80]\n"
        "ldp d8, d9, [sp, #96]\nldp d10, d11, [sp, #112]\nldp d12, d13, [sp, #128]\nldp d14, d15, [sp, #144]\n"
        "add sp, sp, #160\nret\n");
#elif defined(__x86_64__)
// The word below the registers has the control words for floating-point numbers. A function starts with its stack eight
// bytes past a multiple of 16, as after a call.
enum { SAVED = 9, ENTRY = 7 };

__asm__(".text\n.globl " NAME "\n.p2align 4\n" NAME ":\n"
        "pushq %rbp\npushq %rbx\npushq %r12\npushq %r13\npushq %r14\npushq %r15\n"
        "subq $8, %rsp\nstmxcsr (%rsp)\nfnstcw 4(%rsp)\n"
        "movq %rsp, (%rdi)\nmovq %rsi, %rsp\n"
        "ldmxcsr (%rsp)\nfldcw 4(%rsp)\naddq $8, %rsp\n"
        "popq %r15\npopq %r14\npopq %r13\npopq %r12\npopq %rbx\npopq %rbp\nret\n");
#else
#error "Add the registers that a call preserves on this processor."
#endif

// The Here at the end of the region of a stack.
static Here *here_of(Fiber *f) { return (Here *) (f->stack + I_REGION) - 1; }

#define RUNNING (i_here()->processor->running)

#if __has_feature(address_sanitizer)
static void switched(Fiber *from) { __sanitizer_finish_switch_fiber(RUNNING->saved, &from->bottom, &from->extent); }
#else
static void switched(Fiber *from) {}
#endif

static void switch_to(Fiber *to) {
    Processor *p = i_here()->processor;
    Fiber *from = p->running;
    p->running = to;
    p->left = from;
    if (to->stack) here_of(to)->processor = p;
#if __has_feature(address_sanitizer)
    __sanitizer_start_switch_fiber(from->done ? NULL : &from->saved, to->bottom, to->extent);
#endif
#if __has_feature(thread_sanitizer)
    __tsan_switch_to_fiber(to->known, 0);
#endif
    i_exchange(&from->top, to->top);
    if (from->stack) switched(i_here()->processor->left);
}

void i_suspend(void) { switch_to(RUNNING->caller); }

static void begin(void) {
    switched(i_here()->processor->left);
    Fiber *f = RUNNING;
    f->start(f->argument);
    i_end_cells();
    f->done = true;
    i_suspend();
    abort();
}

// A debug build uses 464 bytes per call of the depth test on arm64. mmap reserves the
// range. Only pages touched by the task cost memory. AddressSanitizer adds red zones to
// every frame, and marks the memory of a stack, so that each needs a new one.

// The system takes much longer to map and release a stack than most tasks to run. Keep those
// of tasks that have ended, but not the memory of a deep recursion.
enum { SHALLOW = 256 << 10 };

int64_t i_nanoseconds(void) {
#ifdef __APPLE__
    return (int64_t) clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
#else
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec * INT64_C(1000000000) + now.tv_nsec;
#endif
}

static size_t page_size(void) {
    static size_t page;
    size_t size = I_LOAD(page);
    if (!size) I_STORE(page, size = (size_t) sysconf(_SC_PAGESIZE));
    return size;
}

// Linux does not give huge pages to memory that is marked as a stack.
#ifndef MAP_STACK
#define MAP_STACK 0
#endif

static char *take_spare(Processor *p) {
    char *stack = p->spares;
    p->spares = ((Here *) (stack + I_REGION) - 1)->next;
    p->spare_count--;
    return stack;
}

// The system places a region after the one before, if that place is free. Otherwise reserve twice the size, and give back
// what is before and after the multiple of it.
static char *reserve(Processor *p) {
    if (p->spares) return take_spare(p);
    static char *recent;
    char *last = I_LOAD(recent);
    int flags = MAP_ANON | MAP_PRIVATE | MAP_STACK;
    char *stack = last ? mmap(last - I_REGION, I_REGION, PROT_READ | PROT_WRITE, flags, -1, 0) : MAP_FAILED;
    if (stack != MAP_FAILED && (uintptr_t) stack % I_REGION) {
        munmap(stack, I_REGION);
        stack = MAP_FAILED;
    }
    if (stack == MAP_FAILED) {
        char *both = mmap(NULL, 2 * I_REGION, PROT_READ | PROT_WRITE, flags, -1, 0);
        if (both == MAP_FAILED) return NULL;
        stack = (char *) (((uintptr_t) both + I_REGION - 1) & ~(I_REGION - 1));
        if (stack > both) munmap(both, (size_t) (stack - both));
        size_t after = (size_t) (both + I_REGION - stack);
        if (after) munmap(stack + I_REGION, after);
    }
    I_STORE(recent, stack);
    if (!mprotect(stack, page_size(), PROT_NONE)) return stack;
    munmap(stack, I_REGION);
    return NULL;
}

// A program that waits has time to return what a burst of tasks has used.
void i_trim_stacks(void) {
    Processor *p = i_here()->processor;
    while (p->spare_count > 64) munmap(take_spare(p), I_REGION);
}

// A spare stack has no memory below SHALLOW. A deep recursion leaves something in the page there, if only the addresses that
// its calls return to. To read a page that was never written does not give it memory of its own.
#if __has_feature(thread_sanitizer)
__attribute__((no_sanitize("thread")))
#endif
static bool shallow(Fiber *f) {
#if __has_feature(address_sanitizer)
    return false;
#endif
    const uint64_t *page = (const uint64_t *) (f->stack + I_REGION - SHALLOW);
    uint64_t used = 0;
    for (size_t i = 0; i < 4096 / sizeof *page; i++) used |= page[i];
    return !used;
}

static void release(Fiber *f) {
    if (!shallow(f)) {
        munmap(f->stack, I_REGION);
        return;
    }
    Processor *p = i_here()->processor;
    here_of(f)->next = p->spares;
    p->spares = f->stack;
    p->spare_count++;
}

static Fiber *make(Processor *p, void (*start)(void *), void *argument, I context) {
    Fiber *f = calloc(1, sizeof *f);
    if (!f || !(f->stack = reserve(p))) {
        free(f);
        return NULL;
    }
    f->argument = argument;
    f->locals = context;
    f->start = start;
#if __has_feature(address_sanitizer)
    f->bottom = f->stack + page_size();
    f->extent = (size_t) ((char *) here_of(f) - f->stack) - page_size();
#endif
#if __has_feature(thread_sanitizer)
    f->known = __tsan_create_fiber(0);
#endif
    *here_of(f) = (Here) {.cells = {.threshold = 256}};
    // The first switch to the stack returns to 'begin'.
    void **registers = (void **) here_of(f) - SAVED;
    memset(registers, 0, SAVED * sizeof *registers);
    registers[ENTRY] = (void *) begin;
#ifdef __x86_64__
    registers[0] = (void *) 0x37F00001F80; // the defaults: all exceptions are masked
#endif
    f->top = registers;
    return f;
}

Fiber *i_fiber(void (*start)(void *), void *argument, I context) { // the context can come from another task
    Fiber *f = make(i_here()->processor, start, argument, context);
    if (!f) i_drop(context);
    return f;
}

bool i_resume(Fiber *f) {
    f->caller = RUNNING;
    switch_to(f);
    if (f->done && here_of(f)->leaving.why) i_leaving = here_of(f)->leaving;
    return f->done;
}

// The thread itself has no region, so it must not use anything of i until this returns.
void i_enter(Processor *p, void (*start)(void *), void *argument) {
    Fiber thread = {0}, *f = make(p, start, argument, i_unit);
    if (!f) abort();
    f->caller = p->left = &thread;
    p->running = f;
    here_of(f)->processor = p;
#if __has_feature(address_sanitizer)
    __sanitizer_start_switch_fiber(&thread.saved, f->bottom, f->extent);
#endif
#if __has_feature(thread_sanitizer)
    thread.known = __tsan_get_current_fiber();
    __tsan_switch_to_fiber(f->known, 0);
#endif
    i_exchange(&thread.top, f->top);
#if __has_feature(address_sanitizer)
    __sanitizer_finish_switch_fiber(thread.saved, NULL, NULL);
#endif
    munmap(f->stack, I_REGION);
    free(f);
}

void i_free_fiber(Fiber *f) {
#if __has_feature(thread_sanitizer)
    __tsan_destroy_fiber(f->known);
#endif
    release(f);
    i_drop(f->locals);
    free(f);
}

bool i_on_stack(Fiber *fiber) {
    for (Fiber *f = RUNNING; f; f = f->caller)
        if (fiber == f) return true;
    return false;
}

// Bindings form an immutable list. A child inherits the list at the time
// it starts. Returning from a call restores the list even on a failure.
I i_context(void) { return i_keep(RUNNING->locals); }

I i_p_scoped(I initial, Services *s) { return i_cell(initial); }

I i_p_value_of(I key, Services *s) {
    I value = ((Cell *) key)->value;
    for (I entry = RUNNING->locals; entry != i_unit; entry = I_FIELD(entry, 2)) {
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
    I_FIELD(entry, 2) = RUNNING->locals;
    RUNNING->locals = entry;
    I result = i_apply0(body, i_keep_services(s));
    RUNNING->locals = i_keep(I_FIELD(entry, 2));
    i_drop(entry);
    return result;
}
