// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <sqlite3.h>
#include <stdlib.h>
#include <string.h>

// Connections to the same file take turns writing. A transaction keeps
// its turn until it commits or rolls back. Readers never join this queue.
typedef struct Request {
    struct Request *next;
    Task *task;
} Request;

typedef struct Writers {
    struct Writers *next;
    char *file;
    size_t users;
    sqlite3 *owner;
    Request *head, **tail;
} Writers;

static Writers *writers;

enum { KEPT = 100, BATCH = 256, PATIENCE = 5000 };

typedef struct {
    sqlite3 *db;
    Writers *writers;
    sqlite3_stmt *recent[KEPT];
    int count;
} Connection;

static Writers *queue_for(sqlite3 *db) {
    const char *file = sqlite3_db_filename(db, "main");
    if (!file || !*file) return NULL;
    for (Writers *w = writers; w; w = w->next) {
        if (!strcmp(w->file, file)) {
            w->users++;
            return w;
        }
    }
    Writers *w = calloc(1, sizeof *w);
    if (!w || !(w->file = strdup(file))) abort();
    w->users = 1;
    w->tail = &w->head;
    w->next = writers;
    return writers = w;
}

static void give(Connection *c, bool closing) {
    Writers *w = c->writers;
    if (!w || w->owner != c->db || (!closing && !sqlite3_get_autocommit(c->db))) return;
    w->owner = NULL;
    if (w->head) i_wake(w->head->task);
}

static bool take(Connection *c) {
    Writers *w = c->writers;
    if (!w || w->owner == c->db) return true;
    if (w->owner || w->head) {
        Request request = {.task = i_current};
        *w->tail = &request;
        w->tail = &request.next;
        bool ok = i_poll(NULL, 0, PATIENCE);
        Request **at = &w->head;
        while (*at != &request) at = &(*at)->next;
        *at = request.next;
        if (!*at) w->tail = at;
        if (!ok || w->owner || at != &w->head) {
            if (!w->owner && w->head) i_wake(w->head->task);
            return false;
        }
    }
    w->owner = c->db;
    return true;
}

static void disconnect(Connection *c) {
    if (!c->db) return;
    give(c, true);
    Writers *w = c->writers;
    if (w && !--w->users) {
        Writers **at = &writers;
        while (*at != w) at = &(*at)->next;
        *at = w->next;
        free(w->file);
        free(w);
    }
    for (int i = 0; i < c->count; i++) sqlite3_finalize(c->recent[i]);
    sqlite3_close_v2(c->db);
    c->db = NULL;
}

static void dispose(void *pointer) {
    I_LOCKED;
    disconnect(pointer);
    free(pointer);
}

I i_p_sqlite_close(I handle, Services *s) {
    I_LOCKED;
    disconnect(((Host *) handle)->pointer);
    i_drop(handle);
    return i_unit;
}

// Compare decimal text directly. SQLite's conversion to double would lose
// digits. Invalid values follow all numbers and are ordered by their text.
typedef struct {
    const char *whole, *fraction;
    int digits, places;
    bool negative;
} Decimal;

static bool parts(const char *value, int n, Decimal *d) {
    const char *p = value, *end = value + n;
    bool negative = p < end && *p == '-';
    if (negative) ++p;
    const char *whole = p;
    while (p < end && *p >= '0' && *p <= '9') p++;
    if (p == whole) return false;
    while (whole < p && *whole == '0') whole++;
    int digits = (int) (p - whole);
    if (p < end && (*p++ != '.' || p == end)) return false;
    const char *fraction = p;
    while (p < end && *p >= '0' && *p <= '9') p++;
    if (p != end) return false;
    while (p > fraction && p[-1] == '0') p--;
    int places = (int) (p - fraction);
    *d = (Decimal) {whole, fraction, digits, places, negative && (digits || places)};
    return true;
}

static int lexical(const char *a, int n, const char *b, int m) {
    int r = memcmp(a, b, n < m ? n : m);
    return r ? r : n - m;
}

static int compare(void *unused, int n, const void *first, int m, const void *second) {
    Decimal a, b;
    bool x = parts(first, n, &a), y = parts(second, m, &b);
    if (!x || !y) return x ? -1 : y ? 1 : lexical(first, n, second, m);
    if (a.negative != b.negative) return a.negative ? -1 : 1;
    int r = a.digits - b.digits;
    if (!r) r = memcmp(a.whole, b.whole, a.digits);
    if (!r) r = lexical(a.fraction, a.places, b.fraction, b.places);
    return a.negative ? -r : r;
}

static int progress(void *unused) {
    i_give_way();
    if (!i_asked) return 0;
    i_current->budget = 1;
    return !i_answer();
}

static bool retry(int code, int *waited) {
    if ((code != SQLITE_BUSY && code != SQLITE_LOCKED) || *waited >= PATIENCE || i_leaving.why) return false;
    int delay = *waited < 50 ? *waited + 1 : 50;
    *waited += delay;
    return i_delay(delay, NULL) != 0;
}

static I refused(I failure, int code, I message, Services *s) {
    if (!i_leaving.why) return i_apply2(failure, i_int(code), message, i_keep_services(s));
    i_drop(failure);
    i_drop(message);
    return 0;
}

static I report(sqlite3 *db, I failure, Services *s) {
    return refused(failure, sqlite3_extended_errcode(db), i_text(sqlite3_errmsg(db)), s);
}

static I busy(I failure, Services *s) { return refused(failure, SQLITE_BUSY, i_text("database is locked"), s); }

static int prepare(sqlite3 *db, const char *text, sqlite3_stmt **out, const char **end) {
    int code, waited = 0;
    do code = sqlite3_prepare_v2(db, text, -1, out, end);
    while (retry(code, &waited));
    return code;
}

static int step(sqlite3_stmt *stmt) {
    int code, waited = 0;
    do code = sqlite3_step(stmt);
    while (retry(code, &waited));
    return code;
}

static int script(sqlite3 *db, const char *text) {
    while (*text) {
        sqlite3_stmt *stmt = NULL;
        int code = prepare(db, text, &stmt, &text);
        if (code != SQLITE_OK || !stmt) return code;
        do code = step(stmt);
        while (code == SQLITE_ROW);
        sqlite3_finalize(stmt);
        if (code != SQLITE_DONE) return code;
    }
    return SQLITE_OK;
}

static I connect_db(const char *file, I failure, Services *s) {
    I_LOCKED;
    sqlite3 *db = NULL;
    int mode = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX;
    int code = sqlite3_open_v2(file, &db, mode, NULL);
    if (code == SQLITE_OK) {
        sqlite3_progress_handler(db, 4096, progress, NULL);
        code = sqlite3_create_collation(db, "decimal", SQLITE_UTF8, NULL, compare);
        if (code == SQLITE_OK) code = script(db, "pragma foreign_keys = on; pragma journal_mode = wal");
    }
    if (code != SQLITE_OK) {
        I message = i_text(db ? sqlite3_errmsg(db) : "Cannot open database.");
        if (db) {
            code = sqlite3_extended_errcode(db);
            sqlite3_close_v2(db);
        }
        return refused(failure, code, message, s);
    }
    i_drop(failure);
    Connection *c = calloc(1, sizeof *c);
    if (!c) abort();
    c->db = db;
    c->writers = queue_for(db);
    return i_host(c, dispose);
}

I i_p_sqlite_memory(I failure, Services *s) { return connect_db(":memory:", failure, s); }

I i_p_sqlite_open(I path, I failure, Services *s) {
    char *file = i_c_string(path);
    if (!file) return refused(failure, 1, i_text("Invalid database path."), s);
    I result = connect_db(file, failure, s);
    free(file);
    return result;
}

I i_p_sqlite_script(I handle, I statements, I failure, Services *s) {
    I_LOCKED;
    Connection *c = ((Host *) handle)->pointer;
    char *text = i_c_string(statements);
    I result;
    if (!text || !c->db)
        result = refused(failure, 1, i_text("Invalid script or closed database."), s);
    else if (!take(c))
        result = busy(failure, s);
    else {
        int code = script(c->db, text);
        give(c, false);
        if (code != SQLITE_OK)
            result = report(c->db, failure, s);
        else {
            i_drop(failure);
            result = i_unit;
        }
    }
    free(text);
    i_drop(handle);
    return result;
}

static sqlite3_stmt *lookup(Connection *c, const char *text) {
    for (int i = 0; i < c->count; i++) {
        sqlite3_stmt *stmt = c->recent[i];
        if (strcmp(sqlite3_sql(stmt), text)) continue;
        c->count--;
        memmove(c->recent + i, c->recent + i + 1, (c->count - i) * sizeof stmt);
        return stmt;
    }
    return NULL;
}

static void keep(Connection *c, sqlite3_stmt *stmt) {
    sqlite3_reset(stmt);
    sqlite3_clear_bindings(stmt);
    if (c->count == KEPT) sqlite3_finalize(c->recent[--c->count]);
    memmove(c->recent + 1, c->recent, c->count * sizeof stmt);
    c->recent[0] = stmt;
    c->count++;
}

static int bind_value(sqlite3_stmt *stmt, int index, I value) {
    if (i_is_small(value) || i_is(value, I_INTEGER)) return sqlite3_bind_int64(stmt, index, i_to_int(value));
    if (i_is(value, I_FLOAT)) return sqlite3_bind_double(stmt, index, i_to_float(value));
    if (i_is(value, I_STRING)) {
        Bytes *bytes = (Bytes *) i_p_utf8_encode(i_keep(value), NULL);
        int code =
            sqlite3_bind_text64(stmt, index, (char *) bytes->bytes, bytes->length, SQLITE_TRANSIENT, SQLITE_UTF8);
        i_drop((I) bytes);
        return code;
    }
    if (i_is(value, I_BYTES)) {
        Bytes *bytes = (Bytes *) value;
        // The caller owns the array of values until the statement is reset.
        return sqlite3_bind_blob64(stmt, index, bytes->bytes, bytes->length, SQLITE_STATIC);
    }
    return sqlite3_bind_null(stmt, index);
}

static I column(sqlite3_stmt *stmt, int index, I nothing) {
    switch (sqlite3_column_type(stmt, index)) {
    case SQLITE_INTEGER:
        return i_int(sqlite3_column_int64(stmt, index));
    case SQLITE_FLOAT:
        return i_float(sqlite3_column_double(stmt, index));
    case SQLITE_TEXT: {
        const uint8_t *text = sqlite3_column_text(stmt, index);
        return i_decode(text, sqlite3_column_bytes(stmt, index));
    }
    case SQLITE_BLOB: {
        const void *data = sqlite3_column_blob(stmt, index);
        int length = sqlite3_column_bytes(stmt, index);
        Bytes *out = (Bytes *) i_bytes(length);
        if (length) memcpy(out->bytes, data, length);
        return (I) out;
    }
    default:
        return i_keep(nothing);
    }
}

static I rows(Connection *c, sqlite3_stmt *stmt, Array *values, I nothing, I action, I failure, Services *s) {
    int count = sqlite3_bind_parameter_count(stmt);
    if (count != values->length) {
        char message[160];
        snprintf(message, sizeof message, "The statement's parameter count is %d, but the value count is %lld.", count,
                 (long long) values->length);
        return refused(failure, 1, i_text(message), s);
    }
    for (int i = 0; i < count; i++)
        if (bind_value(stmt, i + 1, values->items[i]) != SQLITE_OK) return report(c->db, failure, s);
    int before = sqlite3_total_changes(c->db);
    int code = step(stmt);
    // The first step can recompile the statement after a schema change.
    int width = sqlite3_column_count(stmt);
    I labels = i_array(width, width), batch = i_array(0, 0);
    for (int i = 0; i < width; i++) I_ITEM(labels, i) = i_text(sqlite3_column_name(stmt, i));
    while (code == SQLITE_ROW) {
        I row = i_array(width, width);
        for (int i = 0; i < width; i++) I_ITEM(row, i) = column(stmt, i, nothing);
        batch = i_push(batch, row);
        code = step(stmt);
        if (action && (code == SQLITE_DONE || ((Array *) batch)->length == BATCH)) {
            I result = I_FREELY(i_apply2(i_keep(action), i_keep(labels), batch, i_keep_services(s)));
            if (!result) {
                i_drop(labels);
                i_drop(failure);
                return 0;
            }
            i_drop(result);
            batch = i_array(0, 0);
        }
    }
    if (code != SQLITE_DONE || action) {
        i_drop(labels);
        i_drop(batch);
        if (code != SQLITE_DONE) return report(c->db, failure, s);
        i_drop(failure);
        return i_unit;
    }
    i_drop(failure);
    I answer = i_set(i_shape(0, NULL, 4, 0, NULL));
    I_FIELD(answer, 0) = labels;
    I_FIELD(answer, 1) = batch;
    I_FIELD(answer, 2) = i_int(before == sqlite3_total_changes(c->db) ? 0 : sqlite3_changes(c->db));
    I_FIELD(answer, 3) = i_int(sqlite3_last_insert_rowid(c->db));
    return answer;
}

static I statement(Connection *c, const char *text, I values, I nothing, I action, I failure, Services *s) {
    if (!text || !c->db) return refused(failure, 1, i_text("Invalid statement or closed database."), s);
    sqlite3_stmt *stmt = lookup(c, text);
    if (!stmt) {
        const char *tail;
        if (prepare(c->db, text, &stmt, &tail) != SQLITE_OK) return report(c->db, failure, s);
        if (!stmt) return refused(failure, 1, i_text("There is no statement."), s);
        if (*tail) {
            sqlite3_stmt *second = NULL;
            int code = prepare(c->db, tail, &second, NULL);
            if (second || code != SQLITE_OK) {
                sqlite3_finalize(stmt);
                sqlite3_finalize(second);
                if (code != SQLITE_OK) return report(c->db, failure, s);
                return refused(failure, 1, i_text("There is more than one statement. 'script' runs several."), s);
            }
        }
    }
    I result;
    if (!sqlite3_stmt_readonly(stmt) && !take(c))
        result = busy(failure, s);
    else
        result = rows(c, stmt, (Array *) values, nothing, action, failure, s);
    keep(c, stmt);
    give(c, false);
    return result;
}

I i_p_sqlite_stream(I handle, I sql, I values, I nothing, I action, I failure, Services *s) {
    I_LOCKED;
    char *text = i_c_string(sql);
    Connection *c = ((Host *) handle)->pointer;
    I result = statement(c, text, values, nothing, action, failure, s);
    free(text);
    i_drop(handle);
    i_drop(values);
    i_drop(nothing);
    if (action) i_drop(action);
    return result;
}

I i_p_sqlite_run(I handle, I sql, I values, I nothing, I failure, Services *s) {
    return i_p_sqlite_stream(handle, sql, values, nothing, 0, failure, s);
}
