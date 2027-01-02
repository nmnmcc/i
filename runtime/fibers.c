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

struct Fiber {
    void *top; // where the registers are while another stack runs
    Fiber *caller;
    char *stack;
    void (*start)(void *);
    void *argument;
    Leaving leaving;
    I locals;
    uint64_t started; // in nanoseconds
    bool done;
#if __has_feature(address_sanitizer)
    void *saved;
    const void *bottom;
    size_t extent;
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
    i_exchange(&from->top, to->top);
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

// A debug build uses 464 bytes per call of the depth test on arm64. mmap reserves the
// range. Only pages touched by the task cost memory. AddressSanitizer adds red zones to
// every frame, and marks the memory of a stack, so that each needs a new one.
#if __has_feature(address_sanitizer)
enum { EXTENT = 512 << 20 };
#else
enum { EXTENT = 96 << 20 };
#endif

// The system takes much longer to map and release a stack than most tasks to run. Keep those
// of tasks that have ended, but not the memory of a deep recursion. The last word of a spare
// stack is the address of the next one.
enum { SHALLOW = 256 << 10 };

static char *spares;
static size_t spare_count;

static uint64_t nanoseconds(void) {
#ifdef __APPLE__
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
#else
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (uint64_t) now.tv_sec * 1000000000 + (uint64_t) now.tv_nsec;
#endif
}

static size_t page_size(void) {
    static size_t page;
    if (!page) page = (size_t) sysconf(_SC_PAGESIZE);
    return page;
}

// Linux does not give huge pages to memory that is marked as a stack.
#ifndef MAP_STACK
#define MAP_STACK 0
#endif

static char **link_of(char *stack) { return (char **) (stack + page_size() + EXTENT) - 1; }

static char *take_spare(void) {
    char *stack = spares;
    spares = *link_of(stack);
    spare_count--;
    return stack;
}

static char *reserve(void) {
    if (spares) return take_spare();
    size_t page = page_size();
    char *stack = mmap(NULL, page + EXTENT, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE | MAP_STACK, -1, 0);
    if (stack == MAP_FAILED) return NULL;
    if (!mprotect(stack, page, PROT_NONE)) return stack;
    munmap(stack, page + EXTENT);
    return NULL;
}

// A program that waits has time to return what a burst of tasks has used.
void i_trim_stacks(void) {
    while (spare_count > 64) munmap(take_spare(), page_size() + EXTENT);
}

// A spare stack has no memory below SHALLOW. A task needs several microseconds to get there,
// because the system has to supply each page, so a shorter one needs no question to the system.
static bool shallow(Fiber *f) {
#if __has_feature(address_sanitizer)
    return false;
#endif
    if (nanoseconds() - f->started < 2000) return true;
#ifdef __APPLE__
    char used = 0;
#else
    unsigned char used = 0;
#endif
    size_t page = page_size();
    return !mincore(f->stack + page + EXTENT - SHALLOW, page, &used) && !(used & 1);
}

static void release(Fiber *f) {
    if (!shallow(f)) {
        munmap(f->stack, page_size() + EXTENT);
        return;
    }
    *link_of(f->stack) = spares;
    spares = f->stack;
    spare_count++;
}

Fiber *i_fiber(void (*start)(void *), void *argument, I context) {
    Fiber *f = calloc(1, sizeof *f);
    if (!f || !(f->stack = reserve())) {
        i_drop(context);
        free(f);
        return NULL;
    }
    f->argument = argument;
    f->locals = context;
    f->start = start;
    f->started = nanoseconds();
#if __has_feature(address_sanitizer)
    f->bottom = f->stack + page_size();
    f->extent = EXTENT;
#endif
    // The first switch to the stack returns to 'begin'.
    void **registers = (void **) (f->stack + page_size() + EXTENT) - SAVED;
    memset(registers, 0, SAVED * sizeof *registers);
    registers[ENTRY] = (void *) begin;
#ifdef __x86_64__
    registers[0] = (void *) 0x37F00001F80; // the defaults: all exceptions are masked
#endif
    f->top = registers;
    return f;
}

bool i_resume(Fiber *f) {
    f->caller = running;
    switch_to(f);
    if (f->done && f->leaving.why) i_leaving = f->leaving;
    return f->done;
}

void i_free_fiber(Fiber *f) {
    release(f);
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
