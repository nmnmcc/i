// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "http.h"
#include <errno.h>
#include <unistd.h>
#include <zlib.h>

static void room(Wire *w, size_t needed) {
    if (needed > SIZE_MAX - length(w) - 1) abort();
    if (w->capacity - w->end > needed) return;
    if (w->start) {
        memmove(w->bytes, data(w), length(w));
        w->end -= w->start;
        w->start = 0;
    }
    if (w->capacity - w->end <= needed) {
        w->capacity = w->end + needed + 1;
        if (w->capacity < 4096) w->capacity = 4096;
        if (w->capacity <= SIZE_MAX / 2) w->capacity *= 2;
        w->bytes = realloc(w->bytes, w->capacity);
        if (!w->bytes) abort();
    }
}

void append(Wire *w, const void *source, size_t size) {
    room(w, size);
    if (size) memcpy(w->bytes + w->end, source, size);
    w->end += size;
    w->bytes[w->end] = 0;
}

void print_to(Wire *w, const char *format, ...) {
    va_list args;
    va_start(args, format);
    int size = vsnprintf(NULL, 0, format, args);
    va_end(args);
    if (size < 0) abort();
    room(w, (size_t) size);
    va_start(args, format);
    vsnprintf((char *) w->bytes + w->end, (size_t) size + 1, format, args);
    va_end(args);
    w->end += (size_t) size;
}

// A connection owns its streams, and callbacks can outlive it. They keep the handle, and it keeps the stream, which then
// has no connection any more.
static void response(void *arg);

// i code can have the handle of a stream longer than its connection has the stream.
static void leave_guard(Guard *guard) {
    if (!guard || __atomic_sub_fetch(&guard->uses, 1, __ATOMIC_ACQ_REL)) return;
    free(guard);
}

static void handle(void *stream);

bool http_handle(I value) { return i_is(value, I_HOST) && ((Host *) value)->close == handle; }

Stream *http_stream(Connection *c, int32_t id) {
    Stream *s = calloc(1, sizeof *s);
    if (!s) abort();
    s->id = id;
    s->connection = c;
    s->lock = c->lock;
    s->guard = c->guard;
    if (s->guard) __atomic_fetch_add(&s->guard->uses, 1, __ATOMIC_RELAXED);
    s->ref = i_shared(i_host(s, handle));
    s->next = c->streams;
    c->streams = s;
    s->headers = i_array(0, 4);
    s->trailers = i_array(0, 0);
    s->tail = &s->first;
    s->limit = INT64_MAX;
    return s;
}

void http_begin(Stream *s) {
    s->received = true;
    s->connection->deadline = 0;
    if (is_server(s->connection)) {
        s->started = true;
        s->started_at = i_ticks();
        i_start_task(&s->task, response, s, NULL);
    }
    signal_stream(s);
}

void http_done(Stream *s) {
    s->complete = true;
    signal_stream(s);
}

void http_abort(Stream *s) {
    s->broken = true;
    s->closed = true;
    if (s->started && !s->websocket && !s->task.finished) i_cancel(&s->task);
    signal_stream(s);
}

void http_chunk(Stream *s, I value) {
    Chunk *part = malloc(sizeof *part);
    if (!part) abort();
    *part = (Chunk) {.value = value};
    *s->tail = part;
    s->tail = &part->next;
    if (i_is(value, I_BYTES))
        s->buffered += ((Bytes *) value)->length;
    else
        s->buffered += 2 * ((String *) value)->length;
    signal_stream(s);
}

I http_next(Stream *s) {
    if (!s->connection || !s->first) return 0;
    Chunk *piece = s->first;
    s->first = piece->next;
    I value = piece->value;
    if (!s->first) s->tail = &s->first;
    free(piece);
    size_t size = i_is(value, I_BYTES) ? (size_t) ((Bytes *) value)->length : 2 * (size_t) ((String *) value)->length;
    s->buffered -= size;
    Connection *c = s->connection;
    if (c->session) nghttp2_session_consume(c->session, s->id, size);
    notify_io(c);
    return value;
}

void http_dispose(Stream *s) {
    s->connection = NULL;
    s->broken = true;
    s->closed = true;
    signal_stream(s);
    i_drop(s->ref);
}

static void handle(void *stream) {
    Stream *s = stream;
    if (s->method) i_drop(s->method);
    if (s->url) i_drop(s->url);
    if (s->goodbye) i_drop(s->goodbye);
    if (s->failure.value) i_drop(s->failure.value);
    i_drop(s->headers);
    i_drop(s->trailers);
    while (s->first) {
        Chunk *chunk = s->first;
        s->first = chunk->next;
        i_drop(chunk->value);
        free(chunk);
    }
    free(s->path);
    free(s->authority);
    free(s->scheme);
    clear_wire(&s->fragments);
    clear_wire(&s->pending);
    leave_guard(s->guard);
    free(s);
}

bool http_flush(Stream *s, bool all) {
    Connection *c = s->connection;
    notify_io(c);
    while (!s->broken && !c->disconnected &&
           (s->sending || unsent(c) > (all ? 0 : 256 * 1024) || (all && c->writing))) {
        if (!wait_for(s)) return false;
    }
    return !s->broken && !c->disconnected;
}

bool http_write(Stream *s, const void *bytes, size_t size, bool last, I trailers) {
    if (s->broken || s->connection->disconnected) return false;
    s->last_write = i_ticks();
    bool ok = s->connection->session ? http2_write(s, bytes, size, last, trailers)
                                     : http1_write(s, bytes, size, last, trailers);
    if (!ok) return false;
    if (s->connection->session) s->connection->writing = true;
    return http_flush(s, last);
}

static bool emit(I action, I chunk) {
    I returned = I_FREELY(i_apply1(i_keep(action), chunk, NULL));
    if (returned) i_drop(returned);
    return returned != 0;
}

static bool decompress(z_stream *z, Bytes *chunk, I action, bool *ended) {
    z->next_in = chunk->bytes;
    z->avail_in = (uInt) chunk->length;
    do {
        if (*ended) {
            if (inflateReset(z) != Z_OK) return false;
            *ended = false;
        }
        Bytes *out = (Bytes *) i_bytes(32768);
        z->next_out = out->bytes;
        z->avail_out = 32768;
        int result = inflate(z, Z_NO_FLUSH);
        out->length = 32768 - z->avail_out;
        if (result == Z_BUF_ERROR && !z->avail_in) {
            i_drop((I) out);
            break;
        }
        if (result != Z_OK && result != Z_STREAM_END) {
            i_drop((I) out);
            return false;
        }
        if (!out->length)
            i_drop((I) out);
        else if (!emit(action, (I) out))
            return false;
        *ended = result == Z_STREAM_END;
    } while (z->avail_in || (!*ended && !z->avail_out));
    return true;
}

static I consume(Stream *s, I action) {
    z_stream z = {0};
    int coding = s->coding;
    bool ended = false;
    if (coding && inflateInit2(&z, coding) != Z_OK) return i_text("Invalid content encoding.");
    const char *problem = "";
    while (i_continue()) {
        I chunk = http_next(s);
        if (!chunk) {
            if (!s->connection) {
                problem = "The connection has closed.";
                break;
            }
            if (s->complete) {
                if (coding && !ended) problem = "Invalid compressed content.";
                break;
            }
            if (s->broken || s->connection->disconnected) {
                problem = "The stream ended unexpectedly.";
                break;
            }
            if (!wait_for(s)) break;
        } else if (coding) {
            bool ok = decompress(&z, (Bytes *) chunk, action, &ended);
            i_drop(chunk);
            if (!ok) {
                problem = "Invalid compressed content.";
                break;
            }
        } else if (!emit(action, chunk))
            break;
    }
    if (coding) inflateEnd(&z);
    return i_leaving.why ? 0 : i_text(problem);
}

enum Operation { READ, TRAILERS_OF, WRITE };

static I operate(Stream *s, enum Operation op, I args) {
    I_HOLDS(s->lock);
    I result = i_unit;
    bool gone = !s->connection || s->ended;
    if (op == WRITE) {
        if (gone)
            result = i_panic("server.serve: the response has ended.");
        else {
            Bytes *bytes = (Bytes *) I_FIELD(args, 0);
            if (bytes->length && !http_write(s, bytes->bytes, (size_t) bytes->length, false, 0)) {
                if (!i_leaving.why) i_leaving = (Leaving) {.why = I_CANCELLED};
                result = 0;
            }
        }
    } else if (gone)
        result = i_panic("http.arriving: the body is gone, because its connection has been closed.");
    else if (op == TRAILERS_OF)
        result = i_keep(i_shared(s->trailers));
    else
        result = consume(s, I_FIELD(args, 0));
    return result;
}

static I operation(I self, I args, I b, I c, I d, Services *services, Sites sites) {
    Stream *s = ((Host *) I_CAPTURED(self, 0))->pointer;
    I result = operate(s, (enum Operation) i_to_int(I_CAPTURED(self, 1)), args);
    i_drop_services(services);
    i_drop(args);
    i_drop(self);
    return result;
}

static I callback(Stream *s, int op) {
    static const Code code = {NULL, operation, -1, 2, "HTTP stream"};
    I action = i_function(&code);
    I_CAPTURED(action, 0) = i_keep(s->ref);
    I_CAPTURED(action, 1) = i_int(op);
    return action;
}

static bool produce(Stream *s, I producer) {
    I trailers = I_FREELY(i_apply1(i_keep(producer), callback(s, WRITE), NULL));
    if (!trailers) return false;
    bool sent = http_write(s, NULL, 0, true, trailers);
    i_drop(trailers);
    return sent;
}

static bool send_body(Stream *s, I payload) {
    if (i_is(payload, I_FUNCTION)) return produce(s, payload);
    Bytes *b = (Bytes *) payload;
    return !b->length || http_write(s, b->bytes, (size_t) b->length, true, 0);
}

// A body that is known leaves together with the headers.
static bool begin_reply(Stream *s, I fields, int64_t size) {
    Connection *c = s->connection;
    bool ok = c->session ? http2_answer(s, fields, size != 0) : http1_answer(s, fields, size);
    if (!ok) return false;
    c->writing = true;
    s->last_write = i_ticks();
    return size > 0 || http_flush(s, true);
}

static bool plain(Stream *s, int status, const char *text) {
    I headers = i_array(0, 1);
    add_header(&headers, "Content-Type", "text/plain; charset=utf-8");
    s->status = status;
    size_t n = s->head ? 0 : strlen(text);
    bool ok = begin_reply(s, headers, (int64_t) n) && (!n || http_write(s, text, n, true, 0));
    i_drop(headers);
    return ok;
}

static bool reply(Stream *s, I response) {
    I fields = I_FIELD(response, 1), payload = I_FIELD(response, 2), talk = I_FIELD(response, 3);
    s->status = (int) i_to_int(I_FIELD(response, 0));
    if (!empty(talk)) {
        if (s->connection->session || !ws_upgrade(s, fields)) return plain(s, 426, "Upgrade Required");
        s->websocket = true;
        if (!begin_reply(s, fields, 0)) return false;
        I result = I_FREELY(i_apply1(i_keep(I_ITEM(talk, 0)), i_keep(s->ref), NULL));
        if (result) i_drop(result);
        ws_finish(s);
        return result != 0;
    }
    bool whole = !i_is(payload, I_FUNCTION);
    char *type = http_header(fields, "content-type");
    s->events = type && !strncasecmp(type, "text/event-stream", 17);
    free(type);
    if (s->head || s->status == 204 || s->status == 304) return begin_reply(s, fields, 0);
    I body = whole ? bytes_of(payload) : i_keep(payload);
    bool ok = begin_reply(s, fields, whole ? ((Bytes *) body)->length : -1) && send_body(s, body);
    i_drop(body);
    return ok;
}

static bool enter(HttpServer *server) {
    if (__atomic_add_fetch(&server->handling, 1, __ATOMIC_SEQ_CST) <= server->concurrency) return true;
    __atomic_fetch_sub(&server->handling, 1, __ATOMIC_SEQ_CST);
    return false;
}

static void leave(HttpServer *server) {
    __atomic_fetch_sub(&server->handling, 1, __ATOMIC_SEQ_CST);
    if (!__atomic_load_n(&server->queued, __ATOMIC_SEQ_CST)) return;
    I_HOLDS(&server->lock);
    i_notify(&server->room, false);
}

// Waits until the server answers fewer requests than it may.
static void queue(HttpServer *server) {
    I_HOLDS(&server->lock);
    __atomic_fetch_add(&server->queued, 1, __ATOMIC_SEQ_CST);
    bool entered;
    while (!(entered = enter(server)) && i_wait(&server->room, 0)) {
    }
    __atomic_fetch_sub(&server->queued, 1, __ATOMIC_SEQ_CST);
    if (!entered) i_notify(&server->room, false);
}

static void response(void *arg) {
    Stream *s = arg;
    Connection *c = s->connection;
    HttpServer *server = c->server;
    bool sent = false, entered = enter(server);
    if (!entered) {
        Held held = i_let_go();
        queue(server);
        entered = !i_leaving.why;
        i_take_back(held);
    }
    if (entered && (!i_continue() || s->broken)) {
        leave(server);
        entered = false;
    }
    if (entered) {
        I reader = s->complete && !s->first ? 0 : callback(s, READ);
        I answer =
            I_FREELY(i_apply4(i_keep(server->answer), i_keep(i_shared(s->method)), i_keep(i_shared(s->url)),
                              i_keep(i_shared(s->headers)), i_optional(reader), i_copy_services(server->services)));
        leave(server);
        if (answer) {
            sent = reply(s, answer);
            i_drop(answer);
        }
    }
    Leaving reason = i_leave();
    if (reason.why == I_PANICS || reason.why == I_FAILS) {
        char *method = i_c_string(i_keep(s->method)), *target = i_c_string(i_keep(s->url));
        char *scheme = strstr(target, "://");
        char *path = scheme ? strchr(scheme + 3, '/') : target;
        if (path) path[strcspn(path, "?#")] = 0;
        fprintf(stderr, "server: %s %s failed.\n", method, path ? path : "/");
        free(method);
        free(target);
        if (reason.why == I_PANICS) i_report(reason.value);
        if (!s->status && !s->broken) sent = plain(s, 500, "Internal Server Error");
    }
    if (reason.value) i_drop(reason.value);
    if (!sent) {
        if (c->session && !s->closed)
            nghttp2_submit_rst_stream(c->session, 0, s->id, NGHTTP2_CANCEL);
        else if (!c->session)
            c->close = true;
    }
    s->ended = true;
    notify_io(c);
}

// Unlink completed handlers only after nghttp2 has stopped referring to their
// data providers. On HTTP/1.1 a connection serves requests in arrival order.
static bool next_request(Connection *c) {
    Stream **link = &c->streams;
    while (*link) {
        Stream *s = *link;
        if ((!s->started || !s->task.finished) || (c->session && !s->closed)) {
            link = &s->next;
            continue;
        }
        if (!c->session && (!s->complete || s->websocket)) c->close = true;
        *link = s->next;
        http_dispose(s);
        if (!c->session && !c->close) {
            c->state = HEADERS;
            if (!c->stopping && !http1_input(c, false)) return false;
        }
    }
    return true;
}

static bool incoming(Connection *c) {
    if (!c->identified) {
        if (!c->tcp.tls) {
            size_t n = length(&c->input);
            if (n > NGHTTP2_CLIENT_MAGIC_LEN) n = NGHTTP2_CLIENT_MAGIC_LEN;
            if (!memcmp(data(&c->input), NGHTTP2_CLIENT_MAGIC, n)) {
                if (n < NGHTTP2_CLIENT_MAGIC_LEN) return true;
                c->tcp.h2 = true;
            }
        }
        c->identified = true;
        if (c->tcp.h2 && !http2_start(c)) return false;
    }
    return c->session ? http2_input(c) : http1_input(c, false);
}

static bool again(void) { return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR; }

// Other processors can have the lock while the system copies the bytes, which takes longer than all else here.
static ssize_t transfer(Connection *c, ssize_t (*call)(Tcp *, void *, size_t), void *bytes, size_t size) {
    Held held = i_let_go();
    ssize_t n = call(&c->tcp, bytes, size);
    int error = errno;
    i_take_back(held);
    errno = error;
    return n;
}

static bool drain(Connection *c) {
    if (c->session && !http2_output(c)) return false;
    c->writing = false;
    while (unsent(c)) {
        Wire *out = &c->leaving;
        if (!length(out)) {
            Wire empty = *out;
            *out = c->output;
            c->output = empty;
        }
        // After a TLS retry, this sends exactly the bytes of the previous attempt, because nothing is added to them.
        ssize_t sent = transfer(c, i_tcp_write, data(out), length(out) > 65536 ? 65536 : length(out));
        if (sent < 0 && again()) break;
        if (sent <= 0) return false;
        skip(out, (size_t) sent);
        if (!unsent(c) && c->session && !http2_output(c)) return false;
    }
    return true;
}

static int timeout(Connection *c) {
    int64_t time = i_ticks(), ms = c->deadline ? c->deadline - time : INT_MAX;
    if (c->server)
        for (Stream *s = c->streams; s; s = s->next) {
            if (!s->started || s->ended || (!s->websocket && !s->events)) continue;
            int64_t left = c->server->quiet - (time - s->last_write);
            if (left <= 0) {
                if (!unsent(c)) {
                    if (s->websocket)
                        ws_ping(s);
                    else if (!s->sending) {
                        if (c->session)
                            http2_write(s, ":\n\n", 3, false, 0);
                        else
                            http1_write(s, ":\n\n", 3, false, 0);
                    }
                }
                s->last_write = time;
                left = c->server->quiet;
            }
            if (left < ms) ms = left;
        }
    return ms <= 0 ? 0 : ms >= INT_MAX ? -1 : (int) ms;
}

enum { PATIENCE = 20 }; // milliseconds

static void drive(Connection *c) {
    uint8_t bytes[32768];
    if (c->server && c->server->tls && !i_tls_start(&c->tcp, c->server->tls, NULL, true)) return;
    while (i_continue() && !c->done) {
        c->notified = false;
        if (c->server) {
            if (!next_request(c)) break;
            if (c->stopping) {
                for (Stream *s = c->streams; s; s = s->next)
                    if (s->started && (s->events || s->websocket)) i_cancel(&s->task);
            }
            if ((c->close || c->stopping) && !c->streams && !unsent(c)) break;
        }
        int ms = timeout(c);
        if (!ms || !drain(c)) break;
        if ((c->close || c->stopping) && !c->streams && !unsent(c)) break;
        for (Stream *s = c->streams; s; s = s->next) signal_stream(s);
        Stream *s = c->streams;
        bool read = c->session || !s || s->buffered < 256 * 1024;
        if (!c->session && s && s->complete && c->state != UPGRADED && length(&c->input)) read = false;
        // Nothing is expected while a request is answered, only the end of the connection. That can wait a moment, which most
        // answers do not take.
        int64_t left = read && c->server && !c->session && s && s->complete && c->state != UPGRADED && !s->ended
                           ? s->started_at + PATIENCE - i_ticks()
                           : 0;
        if (left > 0) {
            read = false;
            if (ms < 0 || left < ms) ms = (int) left;
        }
        if (read && !c->dry) {
            ssize_t n = transfer(c, i_tcp_read, bytes, sizeof bytes);
            if (n > 0) {
                // There is nothing more after a part. If something has come since, the system says so at once.
                c->dry = !c->tcp.tls && (size_t) n < sizeof bytes;
                append(&c->input, bytes, (size_t) n);
                if (!incoming(c)) break;
                if (i_asked && !i_answer()) break;
                continue;
            }
            if (!n || !again()) {
                if (!c->session && c->identified) http1_input(c, true);
                break;
            }
        }
        if (c->notified) continue;
        short events = (read ? c->tcp.read_event : 0) | (unsent(c) ? c->tcp.write_event : 0);
        struct pollfd p = {c->tcp.fd, events, 0};
        bool idle = c->server && !s && !unsent(c);
        if (!(idle ? i_idle(&p, ms) : i_poll(&p, events ? 1 : 0, ms))) break;
        if (p.revents) c->dry = false;
    }
}

static void connection(void *arg) {
    Connection *c = arg;
    drive(c);
    i_current->shield = 2;
    if (c->reusable) {
        i_wake(c->owner);
        return;
    }
    c->disconnected = true;
    for (Stream *s = c->streams; s; s = s->next) {
        if (s->websocket) {
            s->closed = true;
            signal_stream(s);
        } else if (c->server || !s->complete)
            http_abort(s);
        else
            signal_stream(s);
    }
    i_tcp_close(&c->tcp);
    if (is_server(c)) {
        for (Stream *s = c->streams; s; s = s->next) {
            while (s->started && !s->task.finished) {
                if (c->stopping) i_cancel(&s->task);
                i_park();
            }
        }
    } else if (c->owner)
        i_wake(c->owner);
}

void http_clear(Connection *c) {
    if (c->session) nghttp2_session_del(c->session);
    while (c->streams) {
        Stream *s = c->streams;
        c->streams = s->next;
        http_dispose(s);
    }
    clear_wire(&c->input);
    clear_wire(&c->output);
    clear_wire(&c->leaving);
}

// The listening task owns no handler. Its server keeps the connections linked
// until the last handler exits, including its cleanups.
static void release_connection(void *arg) {
    Connection *c = arg;
    {
        I_HOLDS(c->lock);
        http_clear(c);
    }
    Guard *guard = c->guard;
    {
        HttpServer *server = c->server;
        I_HOLDS(&server->lock);
        *c->previous = c->next;
        if (c->next) c->next->previous = c->previous;
        --server->connections;
        if (server->stopping) i_wake(server->owner);
    }
    free(c);
    leave_guard(guard);
}

static void listen_for_requests(void *arg) {
    HttpServer *server = arg;
    while (i_continue() && !server->stopping) {
        int fd = accept(server->fd, NULL, NULL);
        if (fd < 0) {
            if (again()) {
                struct pollfd p = {server->fd, POLLIN, 0};
                if (!i_idle(&p, -1)) break;
            } else if (!i_delay(10, NULL))
                break;
            continue;
        }
        if (!i_nonblocking(fd) || server->connections >= server->max_connections) {
            close(fd);
            continue;
        }
        Connection *c = calloc(1, sizeof *c);
        Guard *guard = malloc(sizeof *guard);
        if (!c || !guard) abort();
        *guard = (Guard) {.uses = 1};
        c->guard = guard;
        c->lock = &guard->lock;
        i_tcp_init(&c->tcp, fd);
        c->server = server;
        c->next = server->links;
        if (c->next) c->next->previous = &c->next;
        server->links = c;
        c->previous = &server->links;
        c->deadline = i_ticks() + 100000;
        server->connections++;
        {
            I_HOLDS(c->lock);
            i_start_task(&c->task, connection, c, NULL);
            c->task.hold = i_host(c, release_connection);
        }
        if (i_asked && !i_answer()) break;
    }
    if (server->stopping) i_wake(server->owner);
}

static void stop_server(HttpServer *server, int64_t grace) {
    server->stopping = true;
    i_cancel(&server->listener);
    while (!server->listener.finished) i_park();
    close(server->fd);
    int64_t start = i_ticks();
    for (Connection *c = server->links; c; c = c->next) {
        I_HOLDS(c->lock);
        c->stopping = true;
        if (!c->streams)
            i_cancel(&c->task);
        else
            notify_io(c);
    }
    while (server->links) {
        int64_t left = grace - (i_ticks() - start);
        if (left > 0)
            i_poll(NULL, 0, left > INT_MAX ? INT_MAX : (int) left);
        else {
            for (Connection *c = server->links; c; c = c->next) {
                I_HOLDS(c->lock);
                i_cancel(&c->task);
                for (Stream *s = c->streams; s; s = s->next)
                    if (s->started) i_cancel(&s->task);
                notify_io(c);
            }
            i_park();
        }
    }
}

I i_p_http_serve(I host, I port, I certificate, I key, I concurrency, I connections, I quiet, I grace, I answer, I body,
                 I failed, Services *services) {
    i_begin_parallel();
    HttpServer server = {.owner = i_current,
                         .answer = i_shared(answer),
                         .services = i_copy_services(services),
                         .max_connections = i_to_int(connections),
                         .concurrency = i_to_int(concurrency),
                         .quiet = i_to_int(quiet)};
    I_HOLDS(&server.lock);
    int64_t number = i_to_int(port), limit = i_to_int(grace);
    char *name = i_c_string(host), *chain = i_c_string(certificate), *secret = i_c_string(key);
    I result = 0;
    if (server.concurrency < 1)
        i_panic("server.serve: 'concurrency' must be greater than 0.");
    else if (server.max_connections < 1)
        i_panic("server.serve: 'connections' must be greater than 0.");
    else if (server.quiet < 1)
        i_panic("server.serve: 'quiet' must be greater than 0.");
    else if (limit < 0)
        i_panic("server.serve: 'grace' must not be negative.");
    else {
        Wire problem = {0};
        bool usable = true, tls = chain && secret && (*chain || *secret);
        if (tls) server.tls = i_tls_server(chain, secret, &usable);
        int actual = number >= 0 && number <= 65535 ? (int) number : -1;
        if (!name)
            print_to(&problem, "The host cannot contain a zero byte.");
        else if (!chain || !secret || (tls && !server.tls))
            print_to(&problem, "The certificate or its key cannot be read: %s", i_tls_error());
        else if (!usable)
            print_to(&problem, "Cannot listen on '%s:%lld': the certificate cannot identify a server.", name,
                     (long long) number);
        else if ((server.fd = i_listen(name, &actual)) < 0) {
            if (errno == EINVAL)
                print_to(&problem, "'%s' is not an IP address or 'localhost'.", name);
            else
                print_to(&problem, "Cannot listen on '%s:%lld': %s", name, (long long) number, strerror(errno));
        }
        if (length(&problem)) {
            result = i_apply1(i_keep(failed), i_text((char *) data(&problem)), i_keep_services(services));
            clear_wire(&problem);
        } else {
            Wire address = {0};
            print_to(&address, strchr(name, ':') ? "%s://[%s]:%d" : "%s://%s:%d", tls ? "https" : "http", name, actual);
            i_start_task(&server.listener, listen_for_requests, &server, NULL);
            result = I_FREELY(i_apply1(i_keep(body), i_text((char *) data(&address)), i_keep_services(services)));
            clear_wire(&address);
            Leaving reason = i_leave();
            int shield = i_current->shield;
            i_current->shield = 2;
            stop_server(&server, limit);
            i_current->shield = shield;
            result = i_conclude(result, reason);
        }
        if (server.tls) i_tls_close(server.tls);
    }
    i_drop_services(server.services);
    i_drop(port);
    i_drop(concurrency);
    i_drop(connections);
    i_drop(quiet);
    i_drop(grace);
    i_drop(answer);
    i_drop(body);
    i_drop(failed);
    free(name);
    free(chain);
    free(secret);
    return result;
}

I i_p_http_wait(Services *services) {
    while (i_poll(NULL, 0, INT_MAX)) {
    }
    return 0;
}

// The sender can wait for the answer between two writes. Its failure belongs
// to the exchange, including when the receiver is already using the response.
static void send_request(void *arg) {
    Stream *s = arg;
    if (i_continue() && !send_body(s, s->producer)) {
        s->failure = i_leave();
        i_shared(s->failure.value);
        if (s->failure.why && s->failure.why != I_CANCELLED && !s->ended) {
            s->interrupted = true;
            i_break(s->caller);
        }
        if (!s->received) s->broken = true;
    }
    signal_stream(s);
}

static void finish_request(Connection *c, Stream *s) {
    c->reusable = !c->disconnected && !s->websocket && !s->broken && s->complete && !s->buffered &&
                  (!s->started || (s->task.finished && !s->failure.why)) && !s->sending && !c->close &&
                  !length(&c->input) && !unsent(c) && !i_current->cancelled &&
                  (!c->session || (s->closed && nghttp2_session_check_request_allowed(c->session)));
    s->ended = true;
    if (s->started) {
        if (!s->task.finished) i_cancel(&s->task);
        while (!s->task.finished) wait_for(s);
    }
    if (s->interrupted) i_mend(i_current);
    c->owner = i_current;
    c->done = true;
    notify_io(c);
    while (!c->task.finished) i_park();
}

static void coding_of(Stream *s) {
    if (s->head || s->status == 204 || s->status == 304) return;
    char *encoding = http_header(s->headers, "content-encoding");
    if (!encoding) return;
    if (!strcasecmp(encoding, "gzip")) s->coding = MAX_WBITS + 16;
    if (!strcasecmp(encoding, "deflate")) s->coding = MAX_WBITS;
    free(encoding);
    if (!s->coding) return;
    I headers = i_array(0, 0);
    for (int64_t i = 0; i < ((Array *) s->headers)->length; i++) {
        I field = I_ITEM(s->headers, i);
        char *name = i_c_string(i_keep(I_FIELD(field, 0)));
        if (name && strcasecmp(name, "content-encoding") && strcasecmp(name, "content-length"))
            headers = i_p_array_push(headers, i_keep(field), NULL);
        free(name);
    }
    i_drop(s->headers);
    s->headers = headers;
}

I http_exchange(Connection *c, Stream *s, I action, I payload, bool upgrade, I failed, Services *services, Url *url,
                Url *next) {
    s->caller = i_current;
    c->identified = true;
    c->deadline = i_ticks() + 100000;
    i_start_task(&c->task, connection, c, NULL);
    if (!upgrade && (i_is(payload, I_FUNCTION) || ((Bytes *) payload)->length)) {
        i_begin_parallel();
        s->producer = i_shared(payload);
        s->started = true;
        i_start_task(&s->task, send_request, s, NULL);
    }
    while (!s->received && !s->broken && !c->disconnected)
        if (!wait_for(s)) break;
    I result = 0;
    if (!i_leaving.why && !s->failure.why) {
        if (!s->received || (upgrade && s->status != 101)) {
            result = i_apply1(i_keep(failed),
                              i_text(upgrade ? "The server does not answer with a WebSocket."
                                             : "The connection ended before a response arrived."),
                              i_keep_services(services));
        } else if (upgrade) {
            result = I_FREELY(i_apply1(i_keep(action), i_keep(s->ref), i_keep_services(services)));
            ws_finish(s);
        } else if (next && http_redirect(s, url, next)) {
            result = i_unit;
        } else {
            coding_of(s);
            result = I_FREELY(i_apply4(i_keep(action), i_int(s->status), i_keep(i_shared(s->headers)),
                                       callback(s, READ), callback(s, TRAILERS_OF), i_keep_services(services)));
        }
    }
    Leaving reason = i_leave();
    int shield = i_current->shield;
    i_current->shield = 2;
    finish_request(c, s);
    i_current->shield = shield;
    if (s->failure.why && s->failure.why != I_CANCELLED) {
        i_merge(&reason, s->failure);
        s->failure = (Leaving) {0};
    }
    return i_conclude(result, reason);
}
