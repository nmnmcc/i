// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <stdlib.h>
#include <string.h>

// Every group runs to completion before its caller returns. The workers therefore borrow
// their inputs and the storage for the results from this one call.
typedef enum { ALL, BOTH, FIRST, SUCCESS } Mode;

typedef struct {
    Mode mode;
    int64_t count, next, size, left;
    Task *tasks, *owner, *winner;
    I first, second, values, result;
    Services *services;
    Leaving reason;
} Group;

static void stop(Group *group, Task *except) {
    for (int64_t n = 0; n < group->size; n++)
        if (group->tasks + n != except) i_cancel(group->tasks + n);
}

static bool choose(Group *group) {
    if (!group->winner) {
        group->winner = i_current;
        stop(group, i_current);
    }
    return group->winner == i_current;
}

static I choose_now(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    i_lock();
    Group *group = ((Host *) I_CAPTURED(self, 0))->pointer;
    if (group) choose(group);
    i_unlock();
    i_drop(self);
    i_drop(args);
    i_drop_services(s);
    return i_unit;
}

static I perform(Group *g, int64_t index) {
    Services *s = i_copy_services(g->services);
    if (g->mode == ALL) return i_shared(I_FREELY(i_apply1(i_keep(g->first), i_int(index), s)));
    if (g->mode == BOTH) return i_shared(I_FREELY(i_apply0(i_keep(index ? g->second : g->first), s)));
    static const Code code = {NULL, choose_now, -1, 1, "win"};
    I callback = i_function(&code), ref = i_host(g, NULL);
    I_CAPTURED(callback, 0) = i_keep(ref);
    I value = i_shared(I_FREELY(i_apply2(i_keep(g->first), i_int(index), callback, s)));
    ((Host *) ref)->pointer = NULL;
    i_drop(ref);
    return value;
}

static void worker(void *argument) {
    Group *g = argument;
    while (!g->winner && g->next < g->count) {
        int64_t index = g->next++;
        I value = i_continue() ? perform(g, index) : 0;
        if (!value) {
            Leaving reason = i_leave();
            i_shared(reason.value);
            if (reason.why == I_PANICS || (g->mode != SUCCESS && choose(g)) || !g->winner)
                i_merge(&g->reason, reason);
            else if (reason.value)
                i_drop(reason.value);
            if (reason.why == I_PANICS) {
                g->winner = i_current;
                stop(g, i_current);
            }
            break;
        }
        if (g->mode == ALL || g->mode == BOTH)
            I_ITEM(g->values, index) = value;
        else if (choose(g))
            g->result = value;
        else
            i_drop(value);
    }
    if (!--g->left) i_wake(g->owner);
}

static I run_with(Group *g) {
    I_LOCKED;
    if (g->count < 1 || g->size < 1 || g->count > INT32_MAX) {
        i_drop(g->first);
        if (g->second) i_drop(g->second);
        return g->count < 1 && g->mode == ALL ? i_array(0, 0) : i_panic("Invalid task count.");
    }
    if (g->size > g->count) g->size = g->count;
    if (g->mode == ALL || g->mode == BOTH) {
        g->values = i_array(0, g->count);
        memset(((Array *) g->values)->items, 0, (size_t) g->count * sizeof(I));
    }
    g->owner = i_current;
    g->tasks = calloc((size_t) g->size, sizeof(Task));
    if (!g->tasks) abort();
    g->left = g->size;
    for (int64_t i = 0; i < g->size; i++) i_start_task(&g->tasks[i], worker, g);
    int saved = i_current->shield;
    while (g->left) {
        if (!i_park()) {
            i_merge(&g->reason, i_leave());
            stop(g, NULL);
            i_current->shield = 2;
        }
    }
    i_current->shield = saved;
    free(g->tasks);
    i_drop(g->first);
    if (g->second) i_drop(g->second);
    if (g->mode == SUCCESS && g->result && g->reason.why == I_FAILS) {
        i_drop(g->reason.value);
        g->reason = (Leaving) {0};
    }
    if (g->values) {
        if (g->reason.why) {
            i_clear(((Array *) g->values)->items, (int) g->count);
            i_drop(g->values);
        } else if (g->mode == BOTH) {
            g->result = i_pair(I_ITEM(g->values, 0), I_ITEM(g->values, 1));
            i_drop(g->values);
        } else {
            ((Array *) g->values)->length = g->count;
            g->result = g->values;
        }
    }
    return i_conclude(g->result, g->reason);
}

// The services that the workers copy are those of this call.
static I run(Group *g) {
    i_begin_parallel();
    i_shared(g->first);
    i_shared(g->second);
    g->services = i_copy_services(g->services);
    I result = run_with(g);
    i_drop_services(g->services);
    return result;
}

I i_p_run_all(I count, I concurrency, I task, Services *s) {
    Group g = {.mode = ALL, .count = i_to_int(count), .size = i_to_int(concurrency), .first = task, .services = s};
    i_drop(count);
    i_drop(concurrency);
    return run(&g);
}

I i_p_run_both(I first, I second, Services *s) {
    Group g = {.mode = BOTH, .count = 2, .size = 2, .first = first, .second = second, .services = s};
    return run(&g);
}

I i_p_run_race(I count, I needs_result, I task, Services *s) {
    Group g = {.mode = i_equal(needs_result, i_true) ? SUCCESS : FIRST,
               .count = i_to_int(count),
               .size = i_to_int(count),
               .first = task,
               .services = s};
    i_drop(count);
    i_drop(needs_result);
    return run(&g);
}
