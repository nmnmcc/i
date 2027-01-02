// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "database.h"
#include <ctype.h>
#include <inttypes.h>
#include <libpq-fe.h>
#include <limits.h>

typedef struct {
    char *statement;
    char name[20];
    bool prepared;
} Statement;

typedef struct {
    PGconn *link;
    bool prepare, busy;
    int count;
    Statement plans[100];
} Database;

static void disconnect(Database *db) {
    if (db->link) PQfinish(db->link);
    db->link = NULL;
}

// Dropping the socket alone can leave a long query running on the server
// until it next writes. Ask the server to stop before discarding the link.
static void cancel(Database *db) {
    if (!db->link || PQstatus(db->link) != CONNECTION_OK) return;
#ifdef LIBPQ_HAS_ASYNC_CANCEL
    PGcancelConn *request = PQcancelCreate(db->link);
    if (!request) return;
    int shield = i_current->shield;
    i_current->shield = 2;
    Leaving reason = i_leave();
    int64_t until = i_ticks() + 5000;
    if (PQcancelStart(request))
        for (;;) {
            PostgresPollingStatusType state = PQcancelPoll(request);
            if (state == PGRES_POLLING_OK || state == PGRES_POLLING_FAILED) break;
            struct pollfd fd = {PQcancelSocket(request), state == PGRES_POLLING_READING ? POLLIN : POLLOUT, 0};
            int64_t left = until - i_ticks();
            if (fd.fd < 0 || left <= 0 || !i_poll(&fd, 1, (int) left) || !fd.revents) break;
        }
    PQcancelFinish(request);
    i_current->shield = shield;
    i_merge(&reason, i_leave());
    i_leaving = reason;
#else
    PGcancel *request = PQgetCancel(db->link);
    if (!request) return;
    char message[256];
    PQcancel(request, message, sizeof message);
    PQfreeCancel(request);
#endif
}

static void release(void *raw) {
    I_LOCKED;
    Database *db = raw;
    disconnect(db);
    for (int i = 0; i < db->count; i++) free(db->plans[i].statement);
    free(db);
}

static bool wait_for(PGconn *link, short events, int64_t until) {
    struct pollfd fd = {PQsocket(link), events, 0};
    if (fd.fd < 0) return false;
    int64_t left = until ? until - i_ticks() : INT_MAX;
    if (left <= 0) return false;
    return i_poll(&fd, 1, until && left < INT_MAX ? (int) left : -1) && fd.revents;
}

static void connection_error(Query *q, Database *db) {
    if (i_leaving.why) cancel(db);
    const char *message = db->link ? PQerrorMessage(db->link) : NULL;
    refused(q, i_text("08000"), message && *message ? message : "The connection was lost.");
    disconnect(db);
}

static I value(PGresult *rows, int column, I nothing) {
    if (PQgetisnull(rows, 0, column)) return i_keep(nothing);
    char *text = PQgetvalue(rows, 0, column);
    int n = PQgetlength(rows, 0, column);
    Oid kind = PQftype(rows, column);
    switch (kind) {
    case 16:
        return i_int(*text == 't');
    case 20:
    case 21:
    case 23:
    case 26:
        return i_int(strtoll(text, NULL, 10));
    case 700:
    case 701:
        return i_float(strtod(text, NULL));
    case 17: {
        size_t length = 0;
        unsigned char *unescaped = PQunescapeBytea((const unsigned char *) text, &length);
        if (!unescaped) abort();
        Bytes *result = (Bytes *) i_bytes((int64_t) length);
        memcpy(result->bytes, unescaped, length);
        PQfreemem(unescaped);
        return (I) result;
    }
    case 1114:
    case 1184: {
        // All connections start in UTC. Infinity and dates before the
        // common era have no representation as an instant of i.
        if (kind == 1184) {
            if (n < 3 || strcmp(text + n - 3, "+00")) break;
            n -= 3;
        }
        char *space = strchr(text, ' ');
        if (!space || (n >= 2 && !strcmp(text + n - 2, "BC"))) break;
        char *formatted = malloc((size_t) n + 2);
        if (!formatted) abort();
        memcpy(formatted, text, n);
        formatted[space - text] = 'T';
        formatted[n] = 'Z';
        formatted[n + 1] = 0;
        I result = i_text(formatted);
        free(formatted);
        return result;
    }
    }
    return i_text(text);
}

static bool receive(Query *q, PGresult *result) {
    int count = PQnfields(result);
    if (!((Array *) q->columns)->length && count) {
        i_drop(q->columns);
        q->columns = i_array(count, count);
        for (int i = 0; i < count; i++) I_ITEM(q->columns, i) = i_text(PQfname(result, i));
    }
    if (PQresultStatus(result) == PGRES_SINGLE_TUPLE) {
        I row = i_array(count, count);
        for (int i = 0; i < count; i++) I_ITEM(row, i) = value(result, i, q->nothing);
        return add_row(q, row);
    }
    if (!count && PQcmdTuples(result)[0]) q->changed = strtoll(PQcmdTuples(result), NULL, 10);
    return true;
}

// libpq owns a portal until the last result has been read. When a callback
// stops early, discard the connection instead of waiting for unrelated rows.
static bool results(Database *db, Query *q, int64_t deadline) {
    PGconn *link = db->link;
    PQsetSingleRowMode(link);
    int left;
    while ((left = PQflush(link)) == 1) {
        if (!wait_for(link, POLLIN | POLLOUT, deadline) || !PQconsumeInput(link)) {
            connection_error(q, db);
            return false;
        }
    }
    if (left < 0) {
        connection_error(q, db);
        return false;
    }
    for (;;) {
        while (PQisBusy(link)) {
            if (!wait_for(link, POLLIN, deadline) || !PQconsumeInput(link)) {
                connection_error(q, db);
                return false;
            }
        }
        PGresult *result = PQgetResult(link);
        if (!result) return !q->code;
        ExecStatusType status = PQresultStatus(result);
        bool more = true;
        switch (status) {
        case PGRES_SINGLE_TUPLE:
        case PGRES_TUPLES_OK:
        case PGRES_COMMAND_OK:
            if (q->nothing) more = receive(q, result);
            break;
        case PGRES_EMPTY_QUERY:
            if (q->nothing) refused(q, i_text("42601"), "There is no statement.");
            break;
        case PGRES_FATAL_ERROR:
        case PGRES_NONFATAL_ERROR:
        case PGRES_BAD_RESPONSE: {
            const char *state = PQresultErrorField(result, PG_DIAG_SQLSTATE);
            refused(q, i_text(state ? state : "08000"), PQresultErrorMessage(result));
            break;
        }
        default:
            refused(q, i_text("0A000"), "This command needs the COPY protocol.");
            more = false;
        }
        PQclear(result);
        if (!more) {
            cancel(db);
            disconnect(db);
            return false;
        }
    }
}

static bool script(Database *db, Query *q, const char *text, int64_t deadline) {
    if (!db->link || !PQsendQuery(db->link, text)) {
        connection_error(q, db);
        return false;
    }
    return results(db, q, deadline);
}

static void quiet(void *arg, const char *message) {}

static bool open_link(Database *db, Query *q, const char *url) {
    if (!url || (strncmp(url, "postgresql://", 13) && strncmp(url, "postgres://", 11))) {
        refused(q, i_text("08001"), "Expected a URL such as postgresql://user:password@host:5432/database.");
        return false;
    }
    db->link = PQconnectStart(url);
    PGconn *link = db->link;
    if (!link || PQstatus(link) == CONNECTION_BAD) {
        connection_error(q, db);
        return false;
    }
    PQsetNoticeProcessor(link, quiet, NULL);
    int64_t timeout = 15;
    PQconninfoOption *options = PQconninfo(link);
    if (options) {
        for (PQconninfoOption *o = options; o->keyword; o++) {
            if (!strcmp(o->keyword, "connect_timeout") && o->val && *o->val) {
                char *end;
                timeout = strtoll(o->val, &end, 10);
                if (*end || timeout < 0 || timeout > INT_MAX) {
                    PQconninfoFree(options);
                    refused(q, i_text("08001"), "Invalid connect_timeout.");
                    return false;
                }
            }
        }
        PQconninfoFree(options);
    }
    int64_t until = timeout ? i_ticks() + timeout * 1000 : 0;
    for (;;) {
        PostgresPollingStatusType next = PQconnectPoll(link);
        if (next == PGRES_POLLING_OK) break;
        if (next == PGRES_POLLING_ACTIVE) continue;
        if (next == PGRES_POLLING_FAILED || !wait_for(link, next == PGRES_POLLING_READING ? POLLIN : POLLOUT, until)) {
            connection_error(q, db);
            return false;
        }
    }
    if (PQsetnonblocking(link, 1)) {
        connection_error(q, db);
        return false;
    }
    return script(db, q,
                  "set client_encoding = 'UTF8'; set time zone 'UTC'; "
                  "set datestyle = 'ISO'; set intervalstyle = 'iso_8601'; set standard_conforming_strings = on",
                  until);
}

I i_pg_open(I address, I prepare, I failure, Services *s) {
    I_LOCKED;
    Database *db = calloc(1, sizeof *db);
    if (!db) abort();
    db->prepare = prepare == i_true;
    i_drop(prepare);
    char *url = i_c_string(address);
    Query q = query(0, 0, failure, s);
    bool ok = open_link(db, &q, url);
    free(url);
    if (!ok && q.code) {
        i_drop(q.code);
        q.code = i_text("08001");
    }
    I result = finish_query(&q);
    if (!result) {
        release(db);
        return 0;
    }
    return i_host(db, release);
}

I i_pg_close(I handle, Services *s) {
    I_LOCKED;
    disconnect(((Host *) handle)->pointer);
    i_drop(handle);
    return i_unit;
}

I i_pg_works(I handle, I idle, Services *s) {
    I_LOCKED;
    Database *db = ((Host *) handle)->pointer;
    bool ok = db->link && PQstatus(db->link) == CONNECTION_OK;
    if (ok && i_to_int(idle) >= 30000) {
        Query q = query(0, 0, 0, s);
        ok = script(db, &q, "select 1", i_ticks() + 5000);
        i_drop(q.columns);
        i_drop(q.rows);
        if (q.code) {
            i_drop(q.code);
            i_drop(q.message);
        }
    }
    i_drop(handle);
    i_drop(idle);
    return i_leaving.why ? 0 : i_bool(ok);
}

static bool in_name(unsigned char c) { return isalnum(c) || c == '_' || c == '$' || c >= 128; }

// PostgreSQL has quoted identifiers, dollar quotes and nested comments.
// Only a question mark between these tokens stands for a parameter.
static char *statement(Query *q, const char *text, int expected) {
    size_t n = strlen(text);
    char *sql = malloc(n + 1 + 6 * (size_t) expected);
    if (!sql) abort();
    char *out = sql;
    int count = 0;
    for (const char *p = text; *p;) {
        const char *start = p;
        if (p[0] == '-' && p[1] == '-')
            p += strcspn(p, "\r\n");
        else if (p[0] == '/' && p[1] == '*') {
            p += 2;
            int level = 1;
            while (*p && level) {
                if (p[0] == '/' && p[1] == '*') {
                    level++;
                    p += 2;
                } else if (p[0] == '*' && p[1] == '/') {
                    level--;
                    p += 2;
                } else
                    p++;
            }
        } else if (*p == '\'' || *p == '"') {
            bool escapes =
                *p == '\'' && p > text && (p[-1] == 'e' || p[-1] == 'E') && (p == text + 1 || !in_name(p[-2]));
            char quote = *p++;
            while (*p) {
                if (escapes && *p == '\\' && p[1])
                    p += 2;
                else if (*p != quote)
                    p++;
                else if (*++p == quote)
                    p++;
                else
                    break;
            }
        } else if (*p == '$' && (p == text || !in_name(p[-1]))) {
            p++;
            if (!isdigit((unsigned char) *p)) {
                while (*p != '$' && in_name(*p)) p++;
                if (*p == '$') {
                    size_t width = ++p - start;
                    char *tag = strndup(start, width);
                    const char *end = strstr(p, tag);
                    free(tag);
                    p = end ? end + width : text + n;
                }
            }
        } else if (*p == '?' && p[1] == '?') {
            p += 2;
            start++;
        } else if (*p == '?') {
            if (++count > expected) break;
            out += snprintf(out, 7, "$%d", count);
            p++;
            continue;
        } else
            p++;
        memcpy(out, start, (size_t) (p - start));
        out += p - start;
    }
    if (count != expected) {
        refused(q, i_text("42601"), "The parameter count does not match the value count.");
        free(sql);
        return NULL;
    }
    *out = 0;
    return sql;
}

typedef struct {
    int size;
    Oid *types;
    const char **values;
    int *lengths, *formats;
} Parameters;

static Parameters parameters(Query *q, I values, int count) {
    Parameters p = {count, calloc(count, sizeof(Oid)), calloc(count, sizeof(char *)), calloc(count, sizeof(int)),
                    calloc(count, sizeof(int))};
    if (count && (!p.types || !p.values || !p.lengths || !p.formats)) abort();
    for (int i = 0; i < count; i++) {
        I v = I_ITEM(values, i);
        if (i_is(v, I_BYTES)) {
            Bytes *b = (Bytes *) v;
            if (b->length > INT_MAX) {
                refused(q, i_text("22001"), "A value is too large.");
                break;
            }
            p.values[i] = (const char *) b->bytes;
            p.lengths[i] = (int) b->length;
            p.formats[i] = 1;
            p.types[i] = 17;
        } else if (i_is(v, I_STRING)) {
            p.values[i] = i_c_string(i_keep(v));
            if (!p.values[i]) {
                refused(q, i_text("22021"), "PostgreSQL text cannot contain a zero byte.");
                break;
            }
        } else if (i_is_small(v) || i_is(v, I_INTEGER) || i_is(v, I_FLOAT)) {
            char number[64];
            if (i_is(v, I_FLOAT))
                snprintf(number, sizeof number, "%.17g", i_to_float(v));
            else
                snprintf(number, sizeof number, "%" PRId64, i_to_int(v));
            p.values[i] = strdup(number);
        }
    }
    return p;
}

static void clear_parameters(Parameters p) {
    for (int i = 0; i < p.size; i++)
        if (!p.formats[i]) free((char *) p.values[i]);
    free(p.values);
    free(p.lengths);
    free(p.formats);
    free(p.types);
}

static bool retryable(Query *q, const char *state) {
    I code = i_text(state);
    bool yes = q->code && i_equal(q->code, code);
    i_drop(code);
    return yes;
}

// Prepare on the second use. The unnamed statement remains available
// when the connection has reached its limit of named statements.
static void execute(Database *db, Query *q, const char *sql, Parameters p) {
    Statement *plan = NULL;
    if (db->prepare) {
        for (int i = 0; i < db->count; i++) {
            if (!strcmp(db->plans[i].statement, sql)) {
                plan = &db->plans[i];
                break;
            }
        }
        if (!plan && db->count < 100) {
            Statement *first = &db->plans[db->count++];
            first->statement = strdup(sql);
            snprintf(first->name, sizeof first->name, "i_%d", db->count);
        }
    }
    if (plan && !plan->prepared) {
        if (!PQsendPrepare(db->link, plan->name, sql, p.size, p.types)) {
            connection_error(q, db);
            return;
        }
        if (!results(db, q, 0)) return;
        plan->prepared = true;
    }
    if (plan) {
        if (!PQsendQueryPrepared(db->link, plan->name, p.size, p.values, p.lengths, p.formats, 0)) {
            connection_error(q, db);
            return;
        }
        if (results(db, q, 0) || !db->link || PQtransactionStatus(db->link) != PQTRANS_IDLE) return;
        // A migration can change the type of a result. DEALLOCATE ALL
        // also invalidates the plan. Never repeat a partially read result.
        bool changed = retryable(q, "0A000");
        if (!changed && !retryable(q, "26000")) return;
        if (((Array *) q->columns)->length) return;
        plan->prepared = false;
        i_drop(q->code);
        i_drop(q->message);
        q->code = q->message = 0;
        if (changed) {
            char drop[48];
            snprintf(drop, sizeof drop, "deallocate %s", plan->name);
            if (!script(db, q, drop, 0)) return;
        }
    }
    if (!PQsendQueryParams(db->link, sql, p.size, p.types, p.values, p.lengths, p.formats, 0)) {
        connection_error(q, db);
        return;
    }
    results(db, q, 0);
}

static I run(I handle, I source, I values, I nothing, I action, I failure, Services *s) {
    I_LOCKED;
    Database *db = ((Host *) handle)->pointer;
    Query q = query(nothing, action, failure, s);
    char *text = i_c_string(source);
    if (!text)
        refused(&q, i_text("42601"), "SQL cannot contain a zero byte.");
    else if (!db->link)
        connection_error(&q, db);
    else if (db->busy)
        refused(&q, i_text("55000"), "A statement is already running on this connection.");
    else {
        db->busy = true;
        if (!values)
            script(db, &q, text, 0);
        else if (((Array *) values)->length > 65535)
            refused(&q, i_text("54000"), "More than 65535 parameters.");
        else {
            int count = (int) ((Array *) values)->length;
            char *sql = statement(&q, text, count);
            if (sql) {
                Parameters p = parameters(&q, values, count);
                if (!q.code) execute(db, &q, sql, p);
                clear_parameters(p);
                free(sql);
            }
        }
        db->busy = false;
    }
    free(text);
    if (values) i_drop(values);
    I result = finish_query(&q);
    i_drop(handle);
    return result;
}

I i_pg_run(I handle, I sql, I values, I nothing, I failure, Services *s) {
    return run(handle, sql, values, nothing, 0, failure, s);
}

I i_pg_stream(I handle, I sql, I values, I nothing, I action, I failure, Services *s) {
    return run(handle, sql, values, nothing, action, failure, s);
}

I i_pg_script(I handle, I sql, I failure, Services *s) { return run(handle, sql, 0, 0, 0, failure, s); }
