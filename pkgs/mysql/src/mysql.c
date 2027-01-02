// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "database.h"
#include <ctype.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <mysql.h>
#include <openssl/err.h>
#include <sys/socket.h>

typedef struct {
    char *storage, *host, *user, *password, *database, *socket, *ca, *cert, *key, *versions;
    unsigned int port, timeout;

    enum { DISABLED, PREFERRED, REQUIRED, VERIFY_CA, VERIFY_IDENTITY } mode;

    bool compress;
} Address;

typedef struct {
    char *text;
    MYSQL_STMT *stmt;
} Statement;

typedef struct {
    Address address;
    MYSQL *link;
    bool prepare, busy, lost, cancelled, transaction, rollback_on_timeout;
    unsigned long thread;
    int64_t deadline;
    unsigned int undone;
    int count;
    Statement plans[100];
} Database;

static int digit(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

static bool decode(char *text) {
    char *out = text;
    for (char *p = text; p && *p; p++) {
        if (*p != '%')
            *out++ = *p;
        else {
            if (!p[1] || !p[2]) return false;
            int a = digit(p[1]), b = digit(p[2]);
            if (a < 0 || b < 0 || (!a && !b)) return false;
            *out++ = (char) (a * 16 + b);
            p += 2;
        }
    }
    if (out) *out = 0;
    return true;
}

static bool number(const char *text, unsigned int *out) {
    if (!*text || text[strspn(text, "0123456789")]) return false;
    unsigned long n = strtoul(text, NULL, 10);
    if (n > UINT_MAX) return false;
    *out = (unsigned int) n;
    return true;
}

static bool option(Address *a, char *key, char *value) {
    if (!decode(key) || !decode(value)) return false;
    if (!strcasecmp(key, "socket"))
        a->socket = value;
    else if (!strcasecmp(key, "connect-timeout"))
        return number(value, &a->timeout);
    else if (!strcasecmp(key, "ssl-mode")) {
        if (!strcasecmp(value, "DISABLED"))
            a->mode = DISABLED;
        else if (!strcasecmp(value, "PREFERRED"))
            a->mode = PREFERRED;
        else if (!strcasecmp(value, "REQUIRED"))
            a->mode = REQUIRED;
        else if (!strcasecmp(value, "VERIFY_CA"))
            a->mode = VERIFY_CA;
        else if (!strcasecmp(value, "VERIFY_IDENTITY"))
            a->mode = VERIFY_IDENTITY;
        else
            return false;
    } else if (!strcasecmp(key, "ssl-ca"))
        a->ca = value;
    else if (!strcasecmp(key, "ssl-cert"))
        a->cert = value;
    else if (!strcasecmp(key, "ssl-key"))
        a->key = value;
    else if (!strcasecmp(key, "tls-version"))
        a->versions = value;
    else if (!strcasecmp(key, "compression")) {
        if (strcasecmp(value, "true") && strcasecmp(value, "false")) return false;
        a->compress = !strcasecmp(value, "true");
    } else if (!strcasecmp(key, "get-server-public-key")) {
        // Connector/C manages server keys itself. It cannot disable the
        // retrieval of a key for an unencrypted connection.
        if (strcasecmp(value, "true")) return false;
    } else
        return false;
    return true;
}

static bool address(Address *a, char *url) {
    if (!url) return false;
    *a = (Address) {.storage = url, .mode = PREFERRED, .port = 3306, .timeout = 15};
    if (!strncmp(url, "mysql://", 8))
        url += 8;
    else if (!strncmp(url, "mariadb://", 10))
        url += 10;
    else
        return false;
    char *query = strchr(url, '?');
    if (query) {
        *query++ = 0;
        while (*query) {
            char *key = query, *next = strchr(key, '&');
            if (next) {
                *next = 0;
                query = next + 1;
            }
            char *value = strchr(key, '=');
            if (!value) return false;
            *value++ = 0;
            if (!option(a, key, value)) return false;
            if (!next) break;
        }
    }
    a->database = strchr(url, '/');
    if (a->database) *a->database++ = 0;
    char *at = strrchr(url, '@');
    if (at) {
        *at = 0;
        a->user = url;
        a->password = strchr(url, ':');
        if (a->password) *a->password++ = 0;
        url = at + 1;
    }
    char *port;
    if (*url == '[') {
        char *end = strchr(++url, ']');
        if (!end || (end[1] && end[1] != ':')) return false;
        *end = 0;
        port = end[1] ? end + 1 : NULL;
    } else
        port = strchr(url, ':');
    if (port) {
        *port++ = 0;
        if (!number(port, &a->port) || !a->port || a->port > 65535) return false;
    }
    a->host = *url ? url : NULL;
    return decode(a->user) && decode(a->password) && decode(a->host) && decode(a->database);
}

static void cancel_query(Database *db);

// OpenSSL keeps its error queue per thread. A failed TLS connection must
// not turn another task's next WANT_READ into an error. Connector/C can
// link a separate, shared copy of OpenSSL alongside the runtime's copy.
static void clear_errors(void) {
    static void (*shared)(void);
    static bool resolved;
    if (!resolved) {
        shared = (void (*)(void)) dlsym(RTLD_NEXT, "ERR_clear_error");
        resolved = true;
    }
    ERR_clear_error();
    if (shared) shared();
}

// Translate a connector wait into a scheduler wait. On cancellation, let
// the suspended connector call return before releasing any of its buffers.
static int wait_for(Database *db, int wanted) {
    int fd = mysql_get_socket(db->link);
    if (db->cancelled) return MYSQL_WAIT_TIMEOUT;
    short events = 0;
    if (wanted & MYSQL_WAIT_READ) events |= POLLIN;
    if (wanted & MYSQL_WAIT_WRITE) events |= POLLOUT;
    if (wanted & MYSQL_WAIT_EXCEPT) events |= POLLPRI;
    int ms = -1;
    if (wanted & MYSQL_WAIT_TIMEOUT) {
        unsigned int delay = mysql_get_timeout_value_ms(db->link);
        ms = delay > INT_MAX ? INT_MAX : (int) delay;
    }
    bool expired = false;
    if (db->deadline) {
        int64_t left = db->deadline - i_ticks();
        expired = left <= 0;
        if (ms < 0 || ms > left) ms = (int) left;
    }
    struct pollfd watch = {fd, events, 0};
    if (expired || !i_poll(&watch, 1, ms)) {
        if (db->busy) cancel_query(db);
        db->cancelled = db->lost = true;
        if (fd >= 0) shutdown(fd, SHUT_RDWR);
        return MYSQL_WAIT_TIMEOUT;
    }
    clear_errors();
    if (watch.revents & (POLLERR | POLLHUP | POLLNVAL)) return wanted & ~MYSQL_WAIT_TIMEOUT;
    int ready = 0;
    if (watch.revents & POLLIN) ready |= MYSQL_WAIT_READ;
    if (watch.revents & POLLOUT) ready |= MYSQL_WAIT_WRITE;
    if (watch.revents & POLLPRI) ready |= MYSQL_WAIT_EXCEPT;
    return ready ? ready : MYSQL_WAIT_TIMEOUT;
}

static void problem(Database *db, Query *q, MYSQL_STMT *stmt) {
    clear_errors();
    unsigned int code = stmt ? mysql_stmt_errno(stmt) : mysql_errno(db->link);
    const char *message = stmt ? mysql_stmt_error(stmt) : mysql_error(db->link);
    if (db->transaction && (code == 1213 || code == 1020 || (code == 1205 && db->rollback_on_timeout)))
        db->undone = code;
    if (code == 1305 && strstr(message, "i_transaction"))
        message = "The transaction did not happen as a whole, because a statement such as 'create table' ended it.";
    if (code == 2006 || code == 2013 || code == 2055 || db->cancelled) {
        code = 0;
        db->lost = true;
    }
    refused(q, i_int(code), message);
}

static bool connect_to(Database *db, Query *q) {
    clear_errors();
    Address *a = &db->address;
    MYSQL *link = db->link = mysql_init(NULL);
    if (!link) abort();
    my_bool tls = a->mode != DISABLED;
    my_bool verify = a->mode == VERIFY_IDENTITY || (a->mode == VERIFY_CA && !a->ca);
    unsigned int local = 0;
    unsigned int protocol = a->socket ? MYSQL_PROTOCOL_SOCKET : MYSQL_PROTOCOL_TCP;
    if (mysql_options(link, MYSQL_OPT_NONBLOCK, NULL) || mysql_options(link, MYSQL_OPT_LOCAL_INFILE, &local) ||
        mysql_options(link, MYSQL_OPT_PROTOCOL, &protocol) || mysql_options(link, MYSQL_SET_CHARSET_NAME, "utf8mb4") ||
        mysql_options(link, MYSQL_OPT_CONNECT_TIMEOUT, &a->timeout) ||
        mysql_options(link, MYSQL_OPT_SSL_ENFORCE, &tls) ||
        mysql_options(link, MYSQL_OPT_SSL_VERIFY_SERVER_CERT, &verify) ||
        (a->ca && mysql_options(link, MYSQL_OPT_SSL_CA, a->ca)) ||
        (a->cert && mysql_options(link, MYSQL_OPT_SSL_CERT, a->cert)) ||
        (a->key && mysql_options(link, MYSQL_OPT_SSL_KEY, a->key)) ||
        (a->versions && mysql_options(link, MYSQL_OPT_TLS_VERSION, a->versions))) {
        refused(q, i_int(0), "The connector refused a connection setting.");
        return false;
    }
    unsigned long flags = CLIENT_FOUND_ROWS | (a->compress ? CLIENT_COMPRESS : 0);
    MYSQL *opened = NULL;
    int wait = mysql_real_connect_start(&opened, link, a->socket ? "localhost" : a->host, a->user, a->password,
                                        a->database, a->port, a->socket, flags);
    while (wait) wait = mysql_real_connect_cont(&opened, link, wait_for(db, wait));
    if (!opened) {
        refused(q, i_int(0), mysql_error(link));
        return false;
    }
    // Connector/C may restore a blocking socket after the TLS handshake.
    int fd = mysql_get_socket(link);
    int mode = fcntl(fd, F_GETFL);
    if (mode < 0 || fcntl(fd, F_SETFL, mode | O_NONBLOCK) < 0) {
        refused(q, i_int(0), "Cannot wait for the database socket.");
        return false;
    }
    if (a->mode >= REQUIRED && !mysql_get_ssl_cipher(link)) {
        refused(q, i_int(0), "The database did not negotiate TLS.");
        return false;
    }
    db->thread = mysql_thread_id(link);
    return true;
}

static void forget(Database *db) {
    for (int i = 0; i < db->count; i++) {
        if (db->plans[i].stmt) mysql_stmt_close(db->plans[i].stmt);
        free(db->plans[i].text);
        db->plans[i] = (Statement) {0};
    }
    db->count = 0;
}

static void disconnect(Database *db) {
    if (!db->link) return;
    if (db->lost) {
        int fd = mysql_get_socket(db->link);
        if (fd >= 0) shutdown(fd, SHUT_RDWR);
    }
    forget(db);
    mysql_close(db->link);
    clear_errors();
    db->link = NULL;
}

static void release(void *raw) {
    I_LOCKED;
    Database *db = raw;
    disconnect(db);
    free(db->address.storage);
    free(db);
}

// A query that computes for a long time can keep its locks even after
// losing its client. Cancel it over a separate, short-lived connection
// while its original connection still owns the thread number.
static void cancel_query(Database *db) {
    if (!db->thread || db->cancelled) return;
    db->cancelled = db->lost = true;
    int shield = i_current->shield;
    i_current->shield = 2;
    Leaving reason = i_leave();
    Database control = {.address = db->address, .deadline = i_ticks() + 5000};
    control.address.timeout = 5;
    Query q = query(0, 0, 0, NULL);
    if (connect_to(&control, &q)) {
        char text[64];
        int n = snprintf(text, sizeof text, "kill query %lu", db->thread);
        int status;
        int wait = mysql_real_query_start(&status, control.link, text, (unsigned long) n);
        while (wait) wait = mysql_real_query_cont(&status, control.link, wait_for(&control, wait));
    }
    disconnect(&control);
    i_drop(q.columns);
    i_drop(q.rows);
    if (q.code) {
        i_drop(q.code);
        i_drop(q.message);
    }
    i_current->shield = shield;
    i_merge(&reason, i_leave());
    i_leaving = reason;
}

static I binary(const char *text, size_t n) {
    Bytes *data = (Bytes *) i_bytes((int64_t) n);
    if (n) memcpy(data->bytes, text, n);
    return (I) data;
}

static I moment(const char *text, size_t n, bool date) {
    if (n >= 64) return i_decode((const uint8_t *) text, n);
    char out[66];
    memcpy(out, text, n);
    if (memchr(out, '.', n)) {
        while (n && out[n - 1] == '0') --n;
        if (n && out[n - 1] == '.') --n;
    }
    if (date && n >= 19) {
        out[10] = 'T';
        out[n++] = 'Z';
    }
    out[n] = 0;
    return i_text(out);
}

static I column(MYSQL_FIELD *field, const char *text, size_t n, I nothing) {
    if (!text) return i_keep(nothing);
    switch (field->type) {
    case MYSQL_TYPE_TINY:
    case MYSQL_TYPE_SHORT:
    case MYSQL_TYPE_LONG:
    case MYSQL_TYPE_LONGLONG:
    case MYSQL_TYPE_INT24:
    case MYSQL_TYPE_YEAR: {
        errno = 0;
        int64_t value = strtoll(text, NULL, 10);
        if (errno != ERANGE) return i_int(value);
        break;
    }
    case MYSQL_TYPE_FLOAT:
    case MYSQL_TYPE_DOUBLE:
        return i_float(strtod(text, NULL));
    case MYSQL_TYPE_BIT: {
        uint64_t value = 0;
        for (size_t i = 0; i < n; i++) value = value * 256 + (unsigned char) text[i];
        if (value <= INT64_MAX) return i_int((int64_t) value);
        char digits[32];
        snprintf(digits, sizeof digits, "%" PRIu64, value);
        return i_text(digits);
    }
    case MYSQL_TYPE_DATETIME:
    case MYSQL_TYPE_TIMESTAMP:
        return moment(text, n, true);
    case MYSQL_TYPE_TIME:
        return moment(text, n, false);
    case MYSQL_TYPE_STRING:
    case MYSQL_TYPE_VAR_STRING:
    case MYSQL_TYPE_VARCHAR:
    case MYSQL_TYPE_BLOB:
    case MYSQL_TYPE_LONG_BLOB:
    case MYSQL_TYPE_MEDIUM_BLOB:
    case MYSQL_TYPE_TINY_BLOB:
        if (field->charsetnr == 63) return binary(text, n);
        break;
    default:
        break;
    }
    return i_decode((const uint8_t *) text, n);
}

static void names(Query *q, MYSQL_FIELD *fields, unsigned int count) {
    i_drop(q->columns);
    q->columns = i_array(count, count);
    for (unsigned int i = 0; i < count; i++) I_ITEM(q->columns, i) = i_text(fields[i].name);
}

static void changed(Query *q, uint64_t n, uint64_t id) {
    if (n <= INT64_MAX) q->changed = (int64_t) n;
    if (id <= INT64_MAX) q->id = (int64_t) id;
}

// A script has no parameters. Send its statements separately so that a
// call that expects one statement never enables multi-statement execution.
static void direct(Database *db, Query *q, const char *text, size_t length) {
    MYSQL *link = db->link;
    int status;
    int wait = mysql_real_query_start(&status, link, text, length);
    while (wait) wait = mysql_real_query_cont(&status, link, wait_for(db, wait));
    if (status) {
        problem(db, q, NULL);
        return;
    }
    MYSQL_RES *result = mysql_use_result(link);
    if (!result) {
        if (mysql_field_count(link))
            problem(db, q, NULL);
        else
            changed(q, mysql_affected_rows(link), mysql_insert_id(link));
        return;
    }
    MYSQL_FIELD *fields = mysql_fetch_fields(result);
    unsigned int count = mysql_num_fields(result);
    if (q->nothing) names(q, fields, count);
    for (;;) {
        MYSQL_ROW row;
        wait = mysql_fetch_row_start(&row, result);
        while (wait) wait = mysql_fetch_row_cont(&row, result, wait_for(db, wait));
        if (!row) {
            if (mysql_errno(link)) problem(db, q, NULL);
            break;
        }
        if (!q->nothing) {
            if (!strcmp(fields[0].name, "@@innodb_rollback_on_timeout") && row[0])
                db->rollback_on_timeout = row[0][0] == '1';
            if (i_asked && !i_answer()) {
                cancel_query(db);
                break;
            }
            continue;
        }
        unsigned long *sizes = mysql_fetch_lengths(result);
        I values = i_array(count, count);
        for (unsigned int i = 0; i < count; i++) I_ITEM(values, i) = column(fields + i, row[i], sizes[i], q->nothing);
        if (!add_row(q, values)) {
            cancel_query(db);
            break;
        }
    }
    if (db->lost) {
        int fd = mysql_get_socket(link);
        if (fd >= 0) shutdown(fd, SHUT_RDWR);
    }
    mysql_free_result(result);
}

static const char *first_token(const char *p) {
    for (;;) {
        while (*p && isspace((unsigned char) *p)) ++p;
        if (*p == '#' || (p[0] == '-' && p[1] == '-' && (unsigned char) p[2] <= ' '))
            p += strcspn(p, "\r\n");
        else if (p[0] == '/' && p[1] == '*' && p[2] != '!' && p[2] != 'M') {
            const char *end = strstr(p + 2, "*/");
            p = end ? end + 2 : p + strlen(p);
        } else
            return p;
    }
}

static void script(Database *db, Query *q, const char *text) {
    const char *start = text, *p = start;
    bool any = false;
    while (*p) {
        p = first_token(p);
        if (!*p) break;
        if (!any && (!strncasecmp(p, "alter ", 6) || !strncasecmp(p, "drop ", 5) || !strncasecmp(p, "create ", 7) ||
                     !strncasecmp(p, "rename ", 7)))
            forget(db);
        if (p[0] == '/' && p[1] == '*') {
            if (p[2] == '!' || p[2] == 'M') any = true;
            const char *end = strstr(p + 2, "*/");
            p = end ? end + 2 : p + strlen(p);
        } else if (*p == '\'' || *p == '"' || *p == '\x60') {
            any = true;
            char quote = *p++;
            while (*p && *p != quote) p++;
            if (*p) ++p;
        } else if (*p == ';') {
            if (any) direct(db, q, start, p - start);
            if (q->code || i_leaving.why) return;
            start = ++p;
            any = false;
        } else {
            if (!isspace((unsigned char) *p)) any = true;
            p++;
        }
    }
    if (any) direct(db, q, start, p - start);
    if (!q->code && strstr(text, "savepoint i_transaction")) db->transaction = strncmp(text, "release ", 8) != 0;
}

I i_my_open(I location, I prepare, I failure, Services *s) {
    I_LOCKED;
    Database *db = calloc(1, sizeof *db);
    if (!db) abort();
    db->prepare = prepare == i_true;
    i_drop(prepare);
    Query q = query(0, 0, failure, s);
    if (!address(&db->address, i_c_string(location))) {
        refused(&q, i_int(0), "Expected a MySQL URL with valid connection settings.");
    } else if (connect_to(db, &q)) {
        script(db, &q,
               "set sql_mode=concat(@@sql_mode,',ANSI_QUOTES,PIPES_AS_CONCAT,NO_BACKSLASH_ESCAPES,STRICT_ALL_TABLES'), "
               "time_zone='+00:00', collation_connection=utf8mb4_bin; select @@innodb_rollback_on_timeout");
    }
    if (q.code) {
        i_drop(q.code);
        q.code = i_int(0);
    }
    if (!finish_query(&q)) {
        release(db);
        return 0;
    }
    return i_host(db, release);
}

I i_my_close(I handle, Services *s) {
    I_LOCKED;
    disconnect(((Host *) handle)->pointer);
    i_drop(handle);
    return i_unit;
}

I i_my_works(I handle, I idle, Services *s) {
    I_LOCKED;
    Database *db = ((Host *) handle)->pointer;
    bool ok = db->link && !db->lost;
    if (ok && i_to_int(idle) >= 30000) {
        clear_errors();
        int result;
        int wait = mysql_ping_start(&result, db->link);
        while (wait) wait = mysql_ping_cont(&result, db->link, wait_for(db, wait));
        ok = !result;
    }
    i_drop(handle);
    i_drop(idle);
    return i_leaving.why ? 0 : i_bool(ok);
}

// Bind data separately from the SQL, including on the first use. When
// reuse is disabled the statement is closed as soon as the result ends.
typedef struct {
    union {
        int64_t integer;
        double real;
    } value;

    unsigned long size;
    I text;
} Parameter;

static void bind_value(MYSQL_BIND *binding, Parameter *p, I value, I nothing) {
    if (i_is_small(value) || i_is(value, I_INTEGER)) {
        binding->buffer_type = MYSQL_TYPE_LONGLONG;
        p->value.integer = i_to_int(value);
        binding->buffer = &p->value.integer;
    } else if (i_is(value, I_FLOAT)) {
        binding->buffer_type = MYSQL_TYPE_DOUBLE;
        p->value.real = i_to_float(value);
        binding->buffer = &p->value.real;
    } else if (i_equal(value, nothing))
        binding->buffer_type = MYSQL_TYPE_NULL;
    else {
        if (i_is(value, I_BYTES)) {
            binding->buffer_type = MYSQL_TYPE_BLOB;
            p->text = i_keep(value);
        } else {
            bool decimal = i_is(value, I_SET);
            binding->buffer_type = decimal ? MYSQL_TYPE_NEWDECIMAL : MYSQL_TYPE_STRING;
            p->text = i_p_utf8_encode(i_keep(decimal ? I_FIELD(value, 0) : value), NULL);
        }
        binding->buffer = ((Bytes *) p->text)->bytes;
        p->size = (unsigned long) ((Bytes *) p->text)->length;
        binding->buffer_length = p->size;
        binding->length = &p->size;
    }
}

typedef struct {
    unsigned long length;
    my_bool absent, truncated;
    char small[257];
} Field;

static I read_field(MYSQL_STMT *stmt, unsigned int n, MYSQL_FIELD *info, MYSQL_BIND *binding, Field *field, I nothing) {
    if (field->absent) return i_keep(nothing);
    unsigned long size = field->length;
    if (size < sizeof field->small) {
        field->small[size] = 0;
        return column(info, field->small, size, nothing);
    }
    // The usual case needs no per-column allocation. A longer value is
    // still available in the connector until the next row is fetched.
    char *large = malloc(size + 1);
    if (!large) abort();
    MYSQL_BIND full = *binding;
    full.buffer = large;
    full.buffer_length = size + 1;
    I result = 0;
    if (!mysql_stmt_fetch_column(stmt, &full, n, 0)) {
        large[size] = 0;
        result = column(info, large, size, nothing);
    }
    free(large);
    return result;
}

static void read_rows(Database *db, Query *q, MYSQL_STMT *stmt) {
    MYSQL_RES *metadata = mysql_stmt_result_metadata(stmt);
    if (!metadata) {
        if (mysql_stmt_field_count(stmt))
            problem(db, q, stmt);
        else
            changed(q, mysql_stmt_affected_rows(stmt), mysql_stmt_insert_id(stmt));
        return;
    }
    MYSQL_FIELD *fields = mysql_fetch_fields(metadata);
    unsigned int count = mysql_num_fields(metadata);
    names(q, fields, count);
    Field *data = calloc(count, sizeof *data);
    MYSQL_BIND *bindings = calloc(count, sizeof *bindings);
    if (!data || !bindings) abort();
    for (unsigned int i = 0; i < count; i++) {
        MYSQL_BIND *bind = &bindings[i];
        bind->buffer_type = MYSQL_TYPE_STRING;
        bind->buffer = data[i].small;
        bind->buffer_length = sizeof data[i].small - 1;
        bind->length = &data[i].length;
        bind->is_null = &data[i].absent;
        bind->error = &data[i].truncated;
    }
    if (mysql_stmt_bind_result(stmt, bindings)) problem(db, q, stmt);
    while (!q->code) {
        int status;
        int wait = mysql_stmt_fetch_start(&status, stmt);
        while (wait) wait = mysql_stmt_fetch_cont(&status, stmt, wait_for(db, wait));
        if (status == MYSQL_NO_DATA) break;
        if (status && status != MYSQL_DATA_TRUNCATED) {
            problem(db, q, stmt);
            break;
        }
        I row = i_array(count, count);
        for (unsigned int i = 0; i < count; i++) {
            I value = read_field(stmt, i, fields + i, bindings + i, data + i, q->nothing);
            if (!value) {
                ((Array *) row)->length = i;
                i_drop(row);
                problem(db, q, stmt);
                break;
            }
            I_ITEM(row, i) = value;
        }
        if (q->code) break;
        if (!add_row(q, row)) {
            cancel_query(db);
            break;
        }
    }
    free(data);
    free(bindings);
    mysql_free_result(metadata);
}

static void execute(Database *db, Query *q, const char *text, I values) {
    if (!*first_token(text)) {
        refused(q, i_int(1065), "There is no statement.");
        return;
    }
    size_t count = (size_t) ((Array *) values)->length;
    Statement *cached = NULL;
    if (db->prepare) {
        for (int i = 0; i < db->count; i++) {
            if (!strcmp(db->plans[i].text, text)) {
                cached = &db->plans[i];
                break;
            }
        }
        if (!cached && db->count < 100) db->plans[db->count++].text = strdup(text);
    }
    if (!count && !cached) {
        direct(db, q, text, strlen(text));
        return;
    }
    MYSQL_STMT *stmt = cached ? cached->stmt : NULL;
    int status, wait;
    if (!stmt) {
        stmt = mysql_stmt_init(db->link);
        if (!stmt) {
            problem(db, q, NULL);
            return;
        }
        wait = mysql_stmt_prepare_start(&status, stmt, text, strlen(text));
        while (wait) wait = mysql_stmt_prepare_cont(&status, stmt, wait_for(db, wait));
        if (status) {
            problem(db, q, stmt);
            mysql_stmt_close(stmt);
            return;
        }
        if (cached) cached->stmt = stmt;
    }
    if (mysql_stmt_param_count(stmt) != count) {
        refused(q, i_int(1210), "The parameter count does not match the value count.");
    } else {
        MYSQL_BIND *bindings = calloc(count, sizeof *bindings);
        Parameter *parameters = calloc(count, sizeof *parameters);
        if (count && (!bindings || !parameters)) abort();
        for (size_t i = 0; i < count; i++) bind_value(bindings + i, parameters + i, I_ITEM(values, i), q->nothing);
        if (count && mysql_stmt_bind_param(stmt, bindings))
            problem(db, q, stmt);
        else {
            wait = mysql_stmt_execute_start(&status, stmt);
            while (wait) wait = mysql_stmt_execute_cont(&status, stmt, wait_for(db, wait));
            if (status)
                problem(db, q, stmt);
            else
                read_rows(db, q, stmt);
        }
        for (size_t i = 0; i < count; i++)
            if (parameters[i].text) i_drop(parameters[i].text);
        free(bindings);
        free(parameters);
    }
    if (db->lost) {
        int fd = mysql_get_socket(db->link);
        if (fd >= 0) shutdown(fd, SHUT_RDWR);
    }
    if (!cached || db->lost || q->code) {
        if (cached) cached->stmt = NULL;
        mysql_stmt_close(stmt);
    } else
        mysql_stmt_free_result(stmt);
}

static I run(I handle, I source, I values, I nothing, I action, I failure, Services *s) {
    I_LOCKED;
    Database *db = ((Host *) handle)->pointer;
    Query q = query(nothing, action, failure, s);
    char *text = i_c_string(source);
    if (!text)
        refused(&q, i_int(1210), "SQL cannot contain a zero byte.");
    else if (!db->link || db->lost)
        refused(&q, i_int(0), "The connection was lost.");
    else if (db->busy)
        refused(&q, i_int(1210), "A statement is already running on this connection.");
    else {
        clear_errors();
        db->busy = true;
        if (!values && !strcmp(text, "rollback")) {
            db->undone = 0;
            db->transaction = false;
        }
        if (db->undone)
            refused(&q, i_int(db->undone), "The server rolled back this transaction.");
        else if (values)
            execute(db, &q, text, values);
        else
            script(db, &q, text);
        db->busy = false;
    }
    free(text);
    if (values) i_drop(values);
    I result = finish_query(&q);
    i_drop(handle);
    return result;
}

I i_my_run(I handle, I sql, I values, I nothing, I failure, Services *s) {
    return run(handle, sql, values, nothing, 0, failure, s);
}

I i_my_stream(I handle, I sql, I values, I nothing, I action, I failure, Services *s) {
    return run(handle, sql, values, nothing, action, failure, s);
}

I i_my_script(I handle, I sql, I failure, Services *s) { return run(handle, sql, 0, 0, 0, failure, s); }
