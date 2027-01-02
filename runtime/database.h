// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#ifndef I_DATABASE_H
#define I_DATABASE_H
#include "tasks.h"
#include <stdlib.h>
#include <string.h>

// Both network drivers return the same sets to i. A statement owns one
// batch. A callback takes the rows and borrows the connection until it
// returns, including when it leaves by cancellation or failure.
typedef struct {
    I columns, rows, nothing, action, failure;
    Services *services;
    int64_t changed, id;
    I code, message;
} Query;

static inline Query query(I nothing, I action, I failure, Services *s) {
    return (Query) {i_array(0, 0), i_array(0, 0), nothing, action, failure, s, 0, 0, 0, 0};
}

static inline void refused(Query *q, I code, const char *message) {
    if (q->code) {
        i_drop(code);
        return;
    }
    q->code = code;
    q->message = i_text(message);
}

static inline bool deliver(Query *q) {
    if (!q->action || !((Array *) q->rows)->length) return true;
    I rows = q->rows;
    q->rows = i_array(0, 0);
    I returned = I_FREELY(i_apply2(i_keep(q->action), i_keep(q->columns), rows, i_keep_services(q->services)));
    if (!returned) return false;
    i_drop(returned);
    return true;
}

static inline bool add_row(Query *q, I row) {
    q->rows = i_p_array_push(q->rows, row, NULL);
    return ((Array *) q->rows)->length % 256 || ((!i_asked || i_answer()) && deliver(q));
}

static inline I finish_query(Query *q) {
    I result = 0;
    if (!i_leaving.why && q->code) {
        result = i_apply2(i_keep(q->failure), q->code, q->message, i_keep_services(q->services));
        q->code = q->message = 0;
    } else if (!i_leaving.why && deliver(q)) {
        if (!q->nothing || q->action)
            result = i_unit;
        else {
            result = i_set(i_shape(0, NULL, 4, 0, NULL));
            I_FIELD(result, 0) = i_keep(q->columns);
            I_FIELD(result, 1) = i_keep(q->rows);
            I_FIELD(result, 2) = i_int(q->changed);
            I_FIELD(result, 3) = i_int(q->id);
        }
    }
    if (q->code) {
        i_drop(q->code);
        i_drop(q->message);
    }
    if (q->action) i_drop(q->action);
    if (q->nothing) i_drop(q->nothing);
    if (q->failure) i_drop(q->failure);
    i_drop(q->columns);
    i_drop(q->rows);
    return result;
}
#endif
