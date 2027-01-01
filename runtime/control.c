// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <errno.h>
#include <time.h>

// A state can outlive its creator. An escape callback instead belongs to a particular call.
enum Action { READ, PUT, UPDATE, EMIT, ESCAPE, ADVANCE };

static I action(I self, I args, I b, I c, I d, Services *services, Sites sites) {
    Cell *cell = (Cell *) I_CAPTURED(self, 0);
    enum Action which = (enum Action) i_to_int(I_CAPTURED(self, 1));
    I result;
    if (!i_is(args, I_SET) || ((Set *) args)->shape->count != (which == READ ? 0 : 1))
        result = i_panic("Invalid callback arguments.");
    else if (cell->object.flags && which == ESCAPE)
        result = i_panic("failures.catch: a failure was raised after the 'catch' that handles it returned.");
    else if (cell->object.flags)
        result = i_panic("A callback was called after its scope ended.");
    else {
        bool changing = which == PUT || which == UPDATE;
        bool outer = changing && cell->owner != i_current;
        if (outer) {
            while (cell->owner)
                if (!i_wait(&cell->waiting, cell->world)) {
                    result = 0;
                    goto done;
                }
            cell->owner = i_current;
        }
        I value = which == READ ? 0 : i_keep(I_FIELD(args, 0));
        switch (which) {
        case READ:
            result = i_keep(cell->value);
            break;
        case PUT:
            i_drop(cell->value);
            cell->value = value;
            result = i_unit;
            break;
        case UPDATE:
            result = i_apply1(value, i_keep(cell->value), i_keep_services(services));
            if (result) {
                i_drop(cell->value);
                cell->value = i_keep(result);
            }
            break;
        case EMIT:
            cell->value = i_p_array_push(cell->value, value, services);
            result = i_unit;
            break;
        case ESCAPE:
            i_leaving = (Leaving) {I_FAILS, (uint64_t) (uintptr_t) cell, value};
            result = 0;
            break;
        case ADVANCE:
            result = i_delay(i_to_int(value), cell);
            i_drop(value);
            break;
        default:
            result = i_panic("Invalid callback.");
        }
        if (outer) {
            cell->owner = NULL;
            i_notify(&cell->waiting, true);
        }
    }
done:
    i_drop(args);
    i_drop(self);
    i_drop_services(services);
    return result;
}

static I callback(I cell, enum Action which) {
    static const Code code = {NULL, action, -1, 2, "callback"};
    I fn = i_function(&code);
    I_CAPTURED(fn, 0) = i_keep(cell);
    I_CAPTURED(fn, 1) = i_int(which);
    return fn;
}

static void finish(I value) {
    Cell *cell = (Cell *) value;
    cell->object.flags = 1;
    i_drop(cell->value);
    cell->value = i_unit;
    i_drop(value);
}

I i_p_cell(I initial, I body, Services *s) {
    I cell = i_cell(initial);
    ((Cell *) cell)->world = i_world();
    I result = i_apply3(body, callback(cell, READ), callback(cell, PUT), callback(cell, UPDATE), i_keep_services(s));
    i_drop(cell);
    return result;
}

I i_p_handle(I body, I success, I failure, Services *s) {
    I cell = i_cell(i_unit);
    I result = i_apply1(body, callback(cell, ESCAPE), i_keep_services(s));
    bool caught = !result && i_leaving.why == I_FAILS && i_leaving.target == cell;
    finish(cell);
    if (caught) {
        i_drop(success);
        I value = i_leaving.value;
        i_leaving = (Leaving) {0};
        return i_apply1(failure, value, i_keep_services(s));
    }
    i_drop(failure);
    if (!result) {
        i_drop(success);
        return 0;
    }
    return i_apply1(success, result, i_keep_services(s));
}

I i_p_collect(I body, Services *s) {
    I cell = i_cell(i_array(0, 0));
    I returned = i_apply1(body, callback(cell, EMIT), i_keep_services(s));
    I result = returned ? i_keep(((Cell *) cell)->value) : 0;
    if (returned) i_drop(returned);
    finish(cell);
    return result;
}

I i_p_imagine(I initial, I body, Services *s) {
    I cell = i_cell(initial);
    World *previous = i_enter_clock();
    ((Cell *) cell)->world = i_world();
    I result = i_apply2(body, callback(cell, READ), callback(cell, ADVANCE), i_keep_services(s));
    i_leave_clock(previous);
    finish(cell);
    return result;
}

static I millis(clockid_t clock) {
    struct timespec t;
    if (clock_gettime(clock, &t)) return i_panic("Cannot read clock.");
    return i_int(t.tv_sec * 1000 + t.tv_nsec / 1000000);
}

I i_p_now(Services *s) { return millis(CLOCK_REALTIME); }

I i_p_ticks(Services *s) { return millis(CLOCK_MONOTONIC); }

I i_p_sleep(I time, Services *s) {
    int64_t ms = i_to_int(time);
    i_drop(time);
    return i_delay(ms, NULL);
}

// A test can observe a panic. A failure or cancellation still leaves the enclosing call.
I i_p_recover(I body, I failure, Services *s) {
    I result = i_apply0(body, i_keep_services(s));
    if (result || i_leaving.why != I_PANICS) {
        i_drop(failure);
        return result;
    }
    I message = i_keep(I_ITEM(i_leaving.value, 0));
    i_drop(i_leaving.value);
    i_leaving = (Leaving) {0};
    return i_apply1(failure, message, i_keep_services(s));
}
