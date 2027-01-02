// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <stdlib.h>

// A suspended coroutine belongs to its one unused continuation. The pause function only
// borrows it, through a cell that is cleared when the coroutine ends.
typedef struct {
    Fiber *stack;
    I body, done, wait, pause, output, input;
    Services *services;
    bool abandoned;
} Coroutine;

static I pause_body(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    Coroutine *co = ((Host *) I_CAPTURED(self, 0))->pointer;
    I result;
    if (!co || !i_on_stack(co->stack) || co->output)
        result = i_panic("coroutines.start: 'pause' was called outside its coroutine.");
    else if (((Set *) args)->shape->count != 1)
        result = i_panic("Invalid arguments to pause.");
    else {
        co->output = i_keep(i_shared(I_FIELD(args, 0)));
        do i_suspend();
        while (!co->input && !co->abandoned);
        result = i_move(&co->input);
        if (co->abandoned) i_leaving = (Leaving) {.why = I_ABANDONED};
    }
    i_drop_services(s);
    i_drop(args);
    i_drop(self);
    return result;
}

static void start(void *arg) {
    Coroutine *co = arg;
    static const Code code = {NULL, pause_body, -1, 1, "pause"};
    I pause = i_function(&code);
    I_CAPTURED(pause, 0) = i_keep(co->pause);
    co->output = i_shared(i_apply1(co->body, pause, i_copy_services(co->services)));
    i_shared(i_leaving.value);
}

static void destroy(Coroutine *co) {
    ((Host *) co->pause)->pointer = NULL;
    i_drop(co->pause);
    i_drop(co->done);
    i_drop(co->wait);
    i_drop_services(co->services);
    i_free_fiber(co->stack);
    free(co);
}

static void abandon(void *pointer) {
    Coroutine *co = pointer;
    if (!co) return;
    Leaving before = i_leaving;
    co->abandoned = true;
    while (!i_resume(co->stack)) {
    }
    if (co->output) i_drop(co->output);
    if (i_leaving.why != I_ABANDONED && i_leaving.value && i_leaving.value != before.value) i_drop(i_leaving.value);
    destroy(co);
    i_leaving = before;
}

static I advance(Coroutine *co);

static I resume(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    Host *owner = (Host *) I_CAPTURED(self, 0);
    Coroutine *co = owner->pointer;
    I result;
    if (!co)
        result = i_panic("coroutines.start: a continuation can be resumed only once.");
    else if (((Set *) args)->shape->count != 1)
        result = i_panic("Invalid arguments to resume.");
    else {
        owner->pointer = NULL;
        co->input = i_keep(i_shared(I_FIELD(args, 0)));
        result = advance(co);
    }
    i_drop_services(s);
    i_drop(args);
    i_drop(self);
    return result;
}

static I advance(Coroutine *co) {
    bool done = i_resume(co->stack);
    while (!done && !co->output) {
        // The body paused an enclosing coroutine, or the running task yielded.
        i_suspend();
        done = i_resume(co->stack);
    }
    I output = i_move(&co->output);
    if (done) {
        I result = output ? i_apply1(i_keep(co->done), output, i_keep_services(co->services)) : 0;
        destroy(co);
        return result;
    }
    static const Code code = {NULL, resume, -1, 1, "resume"};
    I next = i_function(&code);
    I_CAPTURED(next, 0) = i_host(co, abandon);
    return i_apply2(i_keep(co->wait), output, next, i_keep_services(co->services));
}

// Another task can continue a coroutine, whose stack can have references to all that it was given. So it shares with its
// caller whatever goes in or out.
I i_p_coroutine(I body, I done, I wait, Services *services) {
    i_begin_parallel();
    i_shared(body);
    i_shared(done);
    i_shared(wait);
    Coroutine *co = calloc(1, sizeof *co);
    if (!co || !(co->stack = i_fiber(start, co, i_shared(i_context())))) {
        free(co);
        i_drop(body);
        i_drop(done);
        i_drop(wait);
        return i_panic("Cannot create a coroutine stack.");
    }
    co->body = body;
    co->pause = i_shared(i_host(co, NULL));
    co->done = done;
    co->wait = wait;
    co->services = i_copy_services(services);
    return advance(co);
}
