// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "http.h"
#include <ctype.h>

// Only the connection task runs the parser and drains its output. Callbacks
// deliver data and wake readers, but never enter user code or switch stacks.
static Stream *stream(Connection *c, int32_t id) {
    for (Stream *s = c->streams; s; s = s->next)
        if (s->id == id) return s;
    return NULL;
}

static int begin(nghttp2_session *session, const nghttp2_frame *frame, void *arg) {
    Connection *c = arg;
    if (frame->headers.cat == NGHTTP2_HCAT_REQUEST) {
        if (c->stopping) return NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
        http_stream(c, frame->hd.stream_id);
    }
    return 0;
}

static int header(nghttp2_session *session, const nghttp2_frame *frame, const uint8_t *name, size_t n,
                  const uint8_t *value, size_t size, uint8_t flags, void *arg) {
    Stream *s = stream(arg, frame->hd.stream_id);
    if (!s || (s->field_size += n + size + 32) > 65536) return NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
    const char *key = (const char *) name;
    const char *text = (const char *) value;
    if (!strcmp(key, ":method") && !s->method) {
        s->method = i_decode(value, size);
        s->head = !strcmp(text, "HEAD");
    } else if (!strcmp(key, ":path") && !s->path)
        s->path = strndup(text, size);
    else if (!strcmp(key, ":authority") && !s->authority)
        s->authority = strndup(text, size);
    else if (!strcmp(key, ":scheme") && !s->scheme)
        s->scheme = strndup(text, size);
    else if (!strcmp(key, ":status"))
        s->status = atoi(text);
    else if (*key != ':')
        add_header(s->received ? &s->trailers : &s->headers, key, text);
    return 0;
}

static int received(nghttp2_session *session, const nghttp2_frame *frame, void *arg) {
    if (frame->hd.type != NGHTTP2_HEADERS && frame->hd.type != NGHTTP2_DATA) return 0;
    Connection *c = arg;
    Stream *s = stream(c, frame->hd.stream_id);
    if (!s) return 0;
    if (frame->hd.flags & NGHTTP2_FLAG_END_STREAM) http_done(s);
    if (frame->hd.type != NGHTTP2_HEADERS || s->received) return 0;
    if (is_server(c)) {
        if (!s->authority) s->authority = http_header(s->headers, "host");
        if (!s->authority || !s->path || !s->method || !s->scheme) return NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
        Wire url = {0};
        print_to(&url, "%s://%s%s", s->scheme, s->authority, s->path);
        s->url = i_text((char *) data(&url));
        clear_wire(&url);
        add_header(&s->headers, "host", s->authority);
    } else if (s->status < 200) {
        i_drop(s->headers);
        s->headers = i_array(0, 0);
        return 0;
    }
    http_begin(s);
    return 0;
}

static int incoming(nghttp2_session *session, uint8_t flags, int32_t id, const uint8_t *bytes, size_t size, void *arg) {
    Stream *s = stream(arg, id);
    if (s && size) {
        Bytes *chunk = (Bytes *) i_bytes((int64_t) size);
        memcpy(chunk->bytes, bytes, size);
        http_chunk(s, (I) chunk);
    }
    return 0;
}

static int closed(nghttp2_session *session, int32_t id, uint32_t reason, void *arg) {
    Stream *s = stream(arg, id);
    if (s) {
        s->closed = true;
        if (reason || !s->complete)
            http_abort(s);
        else
            signal_stream(s);
    }
    return 0;
}

bool http2_start(Connection *c) {
    nghttp2_session_callbacks *callbacks = NULL;
    nghttp2_option *options = NULL;
    if (nghttp2_session_callbacks_new(&callbacks) || nghttp2_option_new(&options)) abort();
    nghttp2_session_callbacks_set_on_begin_headers_callback(callbacks, begin);
    nghttp2_session_callbacks_set_on_header_callback(callbacks, header);
    nghttp2_session_callbacks_set_on_frame_recv_callback(callbacks, received);
    nghttp2_session_callbacks_set_on_data_chunk_recv_callback(callbacks, incoming);
    nghttp2_session_callbacks_set_on_stream_close_callback(callbacks, closed);
    // A peer can send one window ahead of the consumer, not an unbounded body.
    nghttp2_option_set_no_auto_window_update(options, 1);
    int result = is_server(c) ? nghttp2_session_server_new2(&c->session, callbacks, c, options)
                              : nghttp2_session_client_new2(&c->session, callbacks, c, options);
    nghttp2_option_del(options);
    nghttp2_session_callbacks_del(callbacks);
    if (result) return false;
    nghttp2_settings_entry settings[] = {{NGHTTP2_SETTINGS_MAX_CONCURRENT_STREAMS, 128},
                                         {NGHTTP2_SETTINGS_INITIAL_WINDOW_SIZE, 256 * 1024},
                                         {NGHTTP2_SETTINGS_ENABLE_PUSH, 0}};
    return !nghttp2_submit_settings(c->session, NGHTTP2_FLAG_NONE, settings, is_server(c) ? 2 : 3) &&
           !nghttp2_session_set_local_window_size(c->session, NGHTTP2_FLAG_NONE, 0, 4 * 1024 * 1024);
}

bool http2_input(Connection *c) {
    while (length(&c->input)) {
        nghttp2_ssize consumed = nghttp2_session_mem_recv2(c->session, data(&c->input), length(&c->input));
        if (consumed <= 0) return false;
        skip(&c->input, (size_t) consumed);
    }
    return true;
}

bool http2_output(Connection *c) {
    while (length(&c->output) < 256 * 1024) {
        const uint8_t *bytes;
        nghttp2_ssize n = nghttp2_session_mem_send2(c->session, &bytes);
        if (n < 0) return false;
        if (!n) break;
        append(&c->output, bytes, (size_t) n);
    }
    return true;
}

typedef struct {
    nghttp2_nv *items;
    size_t count;
} Fields;

static void pair(Fields *f, char *name, char *value) {
    for (char *p = name; *p; p++) *p = (char) tolower((unsigned char) *p);
    f->items[f->count++] =
        (nghttp2_nv) {(uint8_t *) name, (uint8_t *) value, strlen(name), strlen(value), NGHTTP2_NV_FLAG_NONE};
}

static void add(Fields *f, const char *name, const char *value) { pair(f, strdup(name), strdup(value)); }

static void headers(Fields *f, I source) {
    for (int64_t i = 0; i < ((Array *) source)->length; i++) {
        I field = I_ITEM(source, i);
        char *name = i_c_string(i_keep(I_FIELD(field, 0))), *value = i_c_string(i_keep(I_FIELD(field, 1)));
        if (!name || !value || !strcasecmp(name, "connection") || !strcasecmp(name, "host") ||
            !strcasecmp(name, "transfer-encoding") || !strcasecmp(name, "content-length") ||
            !strcasecmp(name, "upgrade") || !strcasecmp(name, "keep-alive") || !strcasecmp(name, "proxy-connection")) {
            free(name);
            free(value);
        } else
            pair(f, name, value);
    }
}

static Fields allocate(I source) {
    Fields f = {.items = calloc((size_t) ((Array *) source)->length + 4, sizeof(nghttp2_nv))};
    if (!f.items) abort();
    return f;
}

static void clear(Fields f) {
    for (size_t i = 0; i < f.count; i++) {
        free(f.items[i].name);
        free(f.items[i].value);
    }
    free(f.items);
}

bool http2_request(Stream *s, Url *url, I source, bool body) {
    Fields f = allocate(source);
    pair(&f, strdup(":method"), i_c_string(i_keep(s->method)));
    add(&f, ":scheme", url->tls ? "https" : "http");
    add(&f, ":authority", url->authority);
    add(&f, ":path", url->path);
    headers(&f, source);
    s->id = nghttp2_submit_headers(s->connection->session, body ? 0 : NGHTTP2_FLAG_END_STREAM, -1, NULL, f.items,
                                   f.count, s);
    clear(f);
    return s->id > 0;
}

bool http2_answer(Stream *s, I source, bool body) {
    Fields f = allocate(source);
    char status[16];
    snprintf(status, sizeof status, "%d", s->status);
    add(&f, ":status", status);
    headers(&f, source);
    int r = nghttp2_submit_headers(s->connection->session, body ? 0 : NGHTTP2_FLAG_END_STREAM, s->id, NULL, f.items,
                                   f.count, NULL);
    clear(f);
    return r == 0;
}

static nghttp2_ssize provide(nghttp2_session *session, int32_t id, uint8_t *out, size_t size, uint32_t *flags,
                             nghttp2_data_source *source, void *arg) {
    Stream *s = source->ptr;
    Wire *body = &s->pending;
    if (size > length(body)) size = length(body);
    if (size) memcpy(out, data(body), size);
    skip(body, size);
    if (!length(body)) {
        *flags |= NGHTTP2_DATA_FLAG_EOF;
        s->sending = false;
        signal_stream(s);
    }
    return (nghttp2_ssize) size;
}

bool http2_write(Stream *s, const void *bytes, size_t size, bool last, I trailers) {
    Connection *c = s->connection;
    if (s->closed || s->broken) return false;
    while (s->sending)
        if (!wait_for(s) || s->broken || s->closed) return false;
    if (last && trailers && !empty(trailers)) {
        Fields f = allocate(trailers);
        headers(&f, trailers);
        int result = nghttp2_submit_trailer(c->session, s->id, f.items, f.count);
        clear(f);
        return result == 0;
    }
    if (!size && !last) return true;
    if (size) append(&s->pending, bytes, size);
    nghttp2_data_provider2 provider = {.source.ptr = s, .read_callback = provide};
    if (nghttp2_submit_data2(c->session, last ? NGHTTP2_FLAG_END_STREAM : 0, s->id, &provider)) return false;
    s->sending = true;
    return true;
}
