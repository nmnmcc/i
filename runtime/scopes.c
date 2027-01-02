// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <stdlib.h>

// A panic takes precedence over a failure, a failure over cancellation. Otherwise keep
// the first reason, releasing the value of the other one exactly once.
static int rank(Leaving reason) {
    switch (reason.why) {
    case I_ABANDONED:
        return 4;
    case I_PANICS:
        return 3;
    case I_FAILS:
        return 2;
    case I_CANCELLED:
        return 1;
    default:
        return 0;
    }
}

void i_merge(Leaving *before, Leaving after) {
    if (rank(after) > rank(*before)) {
        Leaving swap = *before;
        *before = after;
        after = swap;
    }
    if (after.why == I_PANICS && (before->why != I_PANICS || before->target != after.target)) i_report(after.value);
    if (after.value) i_drop(after.value);
}

I i_conclude(I result, Leaving reason) {
    if (reason.why)
        i_leaving = reason;
    else if (i_continue())
        return result;
    if (result) i_drop(result);
    return 0;
}

static I protect(I body, Services *s, int shield) {
    int old = i_current->shield;
    i_current->shield = shield;
    I result;
    if (i_continue())
        result = i_apply0(body, i_keep_services(s));
    else {
        i_drop(body);
        result = 0;
    }
    i_current->shield = old;
    return i_conclude(result, i_leave());
}

I i_p_shield(I body, Services *s) { return protect(body, s, i_current->shield + 1); }

I i_p_unshield(I body, Services *s) { return protect(body, s, i_current->shield > 0 ? i_current->shield - 1 : 0); }

static void clean(I fn, Services *s, Leaving *reason) {
    if (reason->why == I_ABANDONED) {
        i_drop(fn);
        return;
    }
    I unit = protect(fn, s, 2);
    if (unit)
        i_drop(unit);
    else
        i_merge(reason, i_leave());
}

I i_p_protect(I body, I cleanup, Services *s) {
    I result = i_apply0(body, i_keep_services(s));
    Leaving reason = i_leave();
    clean(cleanup, s, &reason);
    return i_conclude(result, reason);
}

I i_p_pass_on(I defer, I cleanup, Services *s) { return i_apply1(defer, cleanup, i_keep_services(s)); }

static void clean_freely(I fn, Services *s, Leaving *reason) {
    int held = i_let_go();
    clean(fn, s, reason);
    i_take_back(held);
}

typedef struct Step {
    struct Step *next;
    Task *owner;
    I cleanup, cancel, ref;
    Services *services;
    bool done, broken;
} Step;

typedef struct {
    Task *owner;
    Step *steps;
    size_t count, limit;
} Scope;

// A reference to a step or a scope can escape, but it does not keep the scope alive.
static I finish(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    i_lock();
    Step *step = ((Host *) I_CAPTURED(self, 0))->pointer;
    if (step) {
        if (i_equal(I_FIELD(args, 0), i_true) && !step->broken) {
            // A child panic interrupts this scope only. A test that observes it
            // must still be able to run the rest of the enclosing task.
            step->broken = true;
            i_break(step->owner);
        } else
            step->done = true;
    }
    i_unlock();
    i_drop(self);
    i_drop(args);
    i_drop_services(s);
    return i_unit;
}

static void release(Step *step) {
    i_drop_services(step->services);
    if (step->ref) {
        ((Host *) step->ref)->pointer = NULL;
        i_drop(step->ref);
    }
    if (step->broken) I_STORE(step->owner->broken, step->owner->broken - 1);
    free(step);
}

static void prune(Scope *scope) {
    Step **at = &scope->steps;
    while (*at) {
        Step *step = *at;
        if (!step->done) {
            at = &step->next;
            continue;
        }
        *at = step->next;
        i_drop(step->cancel);
        i_drop(step->cleanup);
        release(step);
        --scope->count;
    }
    scope->limit = 16 + 2 * scope->count;
}

static I add(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    I_LOCKED;
    Scope *scope = ((Host *) I_CAPTURED(self, 0))->pointer;
    bool adopt = ((Set *) args)->shape->count == 2;
    I result = i_unit;
    if (scope) {
        if (scope->count == scope->limit) prune(scope);
        scope->count++;
        Step *step = calloc(1, sizeof *step);
        if (!step) abort();
        step->owner = scope->owner;
        step->cleanup = i_keep(i_shared(I_FIELD(args, adopt ? 1 : 0)));
        step->services = i_copy_services(s);
        step->next = scope->steps;
        scope->steps = step;
        if (adopt) {
            static const Code code = {NULL, finish, -1, 1, "task finished"};
            step->ref = i_host(step, NULL);
            step->cancel = i_keep(i_shared(I_FIELD(args, 0)));
            result = i_function(&code);
            I_CAPTURED(result, 0) = i_keep(step->ref);
            i_shared(step->ref);
        }
    } else if (adopt) {
        I cancelled = I_FREELY(i_apply0(i_keep(I_FIELD(args, 0)), i_keep_services(s)));
        if (cancelled) {
            i_drop(cancelled);
            static const Code code = {NULL, finish, -1, 1, "task finished"};
            result = i_function(&code);
            I_CAPTURED(result, 0) = i_host(NULL, NULL);
        } else
            result = 0;
    } else
        result = i_panic("scopes.defer: the scope has ended.");
    i_drop(self);
    i_drop(args);
    i_drop_services(s);
    return result;
}

I i_p_open_scope(I body, Services *s) {
    Scope scope = {.owner = i_current};
    I ref = i_host(&scope, NULL);
    static const Code code = {NULL, add, -1, 1, "add to scope"};
    I fn = i_function(&code);
    I_CAPTURED(fn, 0) = i_keep(ref);
    I result = i_apply2(body, i_keep(fn), fn, i_keep_services(s));
    Leaving reason = i_leave();
    I_LOCKED;
    ((Host *) ref)->pointer = NULL;
    i_drop(ref);
    while (scope.steps) {
        Step *step = scope.steps;
        if (step->cancel) {
            // Consecutive children are cancelled together, before we wait for any of them.
            for (Step *child = step; child && child->cancel; child = child->next) {
                if (child->done)
                    i_drop(child->cancel);
                else
                    clean_freely(child->cancel, child->services, &reason);
                child->cancel = 0;
            }
        }
        if (step->done)
            i_drop(step->cleanup);
        else
            clean_freely(step->cleanup, step->services, &reason);
        scope.steps = step->next;
        release(step);
    }
    return i_conclude(result, reason);
}
