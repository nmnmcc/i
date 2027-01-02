// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#ifndef I_HTTP_H
#define I_HTTP_H
#include "tcp.h"
#include <string.h>
#include <stdarg.h>
#include <limits.h>
#include <nghttp2/nghttp2.h>

typedef struct HttpServer HttpServer;
typedef struct Connection Connection;
typedef struct Stream Stream;

typedef struct {
    uint8_t *bytes;
    size_t start, end, capacity;
} Wire;

static inline size_t length(Wire *w) { return w->end - w->start; }

static inline uint8_t *data(Wire *w) { return w->bytes + w->start; }

static inline void skip(Wire *w, size_t n) {
    w->start += n;
    if (w->start == w->end) w->start = w->end = 0;
}

void append(Wire *w, const void *source, size_t size);
void print_to(Wire *w, const char *format, ...) __attribute__((format(printf, 2, 3)));

typedef struct Chunk {
    struct Chunk *next;
    I value;
} Chunk;

// The lock of a connection to a server, its streams, and what i code has of them. The last of these frees it.
typedef struct {
    Lock lock;
    int uses;
} Guard;

struct Stream {
    Stream *next;
    Guard *guard;
    Lock *lock;
    Connection *connection;
    int32_t id;
    Task task;
    Task *caller;
    bool interrupted;
    I ref, method, url, headers, trailers, producer;
    Leaving failure;
    int status, coding;
    bool started, received, complete, broken, ended, head, streaming, events;
    bool websocket, closing, closed, masked;
    I goodbye;
    int64_t limit, last_write, started_at;
    Wire fragments;
    int opcode;
    char accept[32];
    Chunk *first, **tail;
    size_t buffered;
    Waiters changed;
    // HTTP/2 sends one data provider per writing call.
    Wire pending;
    bool sending;
    size_t field_size;
    char *authority, *path, *scheme;
};

// The connections of a client have the lock that everything has which has no other.
struct Connection {
    Guard *guard;
    Lock *lock;
    Tcp tcp;
    HttpServer *server;
    Connection *next, **previous;
    Task task, *owner;
    Stream *streams;
    Wire input, output, leaving; // the system gets what is leaving, while tasks add to the output
    nghttp2_session *session;
    bool stopping, done, disconnected, close, writing, identified, ended, reusable;
    bool dry;      // whether the last read has got all that there was
    bool notified; // whether there is something to do that its task does not know yet
    int64_t remaining;

    enum { HEADERS, FIXED, UNTIL_EOF, SIZE, CONTENT, AFTER_CONTENT, TRAILERS, UPGRADED } state;

    int64_t deadline;
};

// A task that has the lock can take that of a connection, but not the other way round.
struct HttpServer {
    Lock lock;
    int fd;
    int64_t max_connections, concurrency, connections, quiet;
    int64_t handling, queued; // how many requests are answered, and how many wait for that
    SSL_CTX *tls;
    Task listener, *owner;
    I answer;
    Services *services;
    Connection *links;
    Waiters room;
    bool stopping;
};

typedef struct {
    char *address, *host, *authority, *path;
    int port;
    bool tls, h2;
} Url;

static inline bool is_server(Connection *c) { return c->server != NULL; }

static inline void signal_stream(Stream *s) { i_notify(&s->changed, true); }

static inline bool wait_for(Stream *s) { return i_wait(&s->changed, 0); }

static inline bool empty(I items) { return !((Array *) items)->length; }

static inline I bytes_of(I value) {
    return i_is(value, I_BYTES) ? i_keep(value) : i_p_utf8_encode(i_keep(value), NULL);
}

static inline void notify_io(Connection *c) {
    if (i_current == &c->task) return;
    c->notified = true;
    i_wake(&c->task);
}

static inline size_t unsent(Connection *c) { return length(&c->output) + length(&c->leaving); }

static inline void clear_wire(Wire *wire) {
    free(wire->bytes);
    *wire = (Wire) {0};
}

bool parse_url(Url *url, const char *text);
void clear_url(Url *url);
char *http_header(I headers, const char *key);
void add_header(I *headers, const char *name, const char *value);
bool http_token(const char *name);
bool http_handle(I value);
Stream *http_stream(Connection *c, int32_t id);
void http_begin(Stream *s);
void http_chunk(Stream *s, I value);
I http_next(Stream *s);
void http_abort(Stream *s);
void http_done(Stream *s);
bool http_flush(Stream *s, bool all);
bool http_write(Stream *s, const void *bytes, size_t size, bool last, I trailers);
void http_dispose(Stream *s);
void http_clear(Connection *c);
bool http_redirect(Stream *s, Url *url, Url *next);
I http_exchange(Connection *c, Stream *s, I action, I payload, bool upgrade, I failed, Services *services, Url *url,
                Url *next);
bool http1_input(Connection *c, bool eof);
bool http1_request(Stream *s, Url *url, I fields, I payload, bool upgrade);
bool http1_answer(Stream *s, I headers, int64_t size);
bool http1_write(Stream *s, const void *bytes, size_t size, bool last, I trailers);
bool http2_start(Connection *c);
bool http2_input(Connection *c);
bool http2_output(Connection *c);
bool http2_request(Stream *s, Url *url, I fields, bool body);
bool http2_answer(Stream *s, I fields, bool body);
bool http2_write(Stream *s, const void *bytes, size_t size, bool last, I trailers);
bool ws_request(Stream *s);
bool ws_upgrade(Stream *s, I headers);
bool ws_input(Stream *s);
void ws_ping(Stream *s);
void ws_finish(Stream *s);
#endif
