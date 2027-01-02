// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <stdlib.h>

typedef struct {
    Task task;
    Services *services;
    I body, cancelled, failure, ended;
    I result, problem;
    Leaving reason;
    Waiters waiting;
    bool observed;
    uint64_t world;
} Background;

static void dispose(void *pointer) {
    Background *work = pointer;
    if (work->result) i_drop(work->result);
    if (work->problem) i_drop(work->problem);
    if (work->reason.value) i_drop(work->reason.value);
    i_drop(work->cancelled);
    i_drop(work->failure);
    free(work);
}

static void begin(void *argument) {
    Background *work = argument;
    if (i_continue())
        work->result = i_shared(I_FREELY(i_apply0(work->body, i_keep_services(work->services))));
    else
        i_drop(work->body);
    work->reason = i_leave();
    i_shared(work->reason.value);
    i_current->shield = 2;
    if (work->result && !work->observed) {
        I message = I_FREELY(i_apply1(i_keep(work->failure), i_keep(work->result), i_keep_services(work->services)));
        if (!message)
            i_merge(&work->reason, i_leave());
        else if (!((String *) message)->length)
            i_drop(message);
        else if (i_testing)
            work->problem = i_shared(message);
        else {
            char *description = i_c_string(message);
            fprintf(stderr, "A task failed, and nothing was waiting for it: %s\n", description ? description : "");
            free(description);
        }
    }
    // A test can still observe a failure before its scope closes. Keep the
    // final check registered for that case, without interrupting the test.
    if (work->problem) {
        i_drop(work->ended);
        i_drop_services(work->services);
    } else {
        I result = i_apply1(work->ended, i_bool(work->reason.why == I_PANICS), work->services);
        if (result)
            i_drop(result);
        else
            i_merge(&work->reason, i_leave());
        i_shared(work->reason.value);
    }
    i_notify(&work->waiting, true);
}

enum Action { AWAIT, CANCEL, SIGNAL, FINISH };

static I end(Background *work, enum Action action, Services *s) {
    if (action == CANCEL || action == SIGNAL) i_cancel(&work->task);
    if (action == SIGNAL) return i_unit;
    if (action == AWAIT) work->observed = true;
    while (!work->task.finished)
        if (!i_wait(&work->waiting, work->world)) return 0;
    if (work->reason.why == I_PANICS) {
        i_leaving = work->reason;
        i_keep(i_leaving.value);
        return 0;
    }
    if (action == FINISH && !work->observed && work->problem) return i_panic_text(i_keep(work->problem));
    if (action != AWAIT) return i_unit;
    if (work->result) return i_keep(work->result);
    return I_FREELY(i_apply0(i_keep(work->cancelled), i_keep_services(s)));
}

static I operation(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    I_LOCKED;
    Background *work = ((Host *) I_CAPTURED(self, 0))->pointer;
    enum Action which = (enum Action) i_to_int(I_CAPTURED(self, 1));
    I result = end(work, which, s);
    i_drop(args);
    i_drop(self);
    i_drop_services(s);
    return result;
}

static I callback(I ref, enum Action action) {
    static const Code code = {NULL, operation, -1, 2, "task"};
    I fn = i_function(&code);
    I_CAPTURED(fn, 0) = i_keep(ref);
    I_CAPTURED(fn, 1) = i_int(action);
    return fn;
}

I i_p_launch(I body, I cancelled, I failure, I adopt, Services *s) {
    i_begin_parallel();
    I_LOCKED;
    Background *work = calloc(1, sizeof *work);
    if (!work) abort();
    I ref = i_host(work, dispose);
    work->task.running = true;
    work->world = i_world();
    work->body = i_shared(body);
    work->cancelled = i_shared(cancelled);
    work->failure = i_shared(failure);
    i_shared(ref);
    work->ended = i_shared(i_apply2(adopt, callback(ref, SIGNAL), callback(ref, FINISH), i_keep_services(s)));
    if (!work->ended) {
        i_drop(body);
        i_drop(ref);
        return 0;
    }
    bool stopped = work->task.cancelled;
    work->services = i_copy_services(s);
    i_start_task(&work->task, begin, work);
    work->task.hold = ref;
    if (stopped) i_cancel(&work->task);
    return i_pair(callback(ref, AWAIT), callback(ref, CANCEL));
}

I i_p_leave(Services *s) {
    i_leaving = (Leaving) {.why = I_CANCELLED};
    return 0;
}

I i_p_is_stopped(Services *s) { return i_bool(i_current->cancelled); }

// Joining a cancelled task leaves the call, even when nobody cancelled
// this worker. A worker can then record the interruption and take another job.
I i_p_run_to_end(I body, Services *s) {
    I result = i_apply0(body, i_keep_services(s));
    if (result) return i_optional(result);
    if (i_leaving.why != I_CANCELLED || i_current->cancelled || i_current->broken) return 0;
    i_leave();
    return i_optional(0);
}
