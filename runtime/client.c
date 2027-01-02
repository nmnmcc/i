// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "http.h"
#include <errno.h>

// Each client owns its trust store and its idle connections. Lending a
// connection removes it from the list until the whole response has arrived.
typedef struct Idle {
    Connection connection;
    struct Idle *next;
    char *authority;
    bool tls, h2;
    int64_t expires;
} Idle;

typedef struct {
    char *certificates;
    SSL_CTX *tls;
    Idle *idle;
    int count;
} Client;

static void dispose(Idle *entry) {
    if (entry->connection.tcp.fd >= 0) i_tcp_close(&entry->connection.tcp);
    http_clear(&entry->connection);
    free(entry->authority);
    free(entry);
}

static void close_client(void *arg) {
    I_LOCKED;
    Client *client = arg;
    while (client->idle) {
        Idle *entry = client->idle;
        client->idle = entry->next;
        dispose(entry);
    }
    if (client->tls) i_tls_close(client->tls);
    free(client->certificates);
    free(client);
}

I i_p_http_client(I authority, Services *services) {
    Client *client = calloc(1, sizeof *client);
    if (!client) abort();
    client->certificates = i_c_string(authority);
    return i_host(client, close_client);
}

static Idle *borrow(Client *client, Url *url, bool upgrade, const char **problem) {
    int64_t now = i_ticks();
    for (Idle **p = &client->idle; *p && !upgrade;) {
        Idle *entry = *p;
        struct pollfd fd = {entry->connection.tcp.fd, POLLIN, 0};
        bool stale = now >= entry->expires || poll(&fd, 1, 0) != 0;
        if (!stale &&
            (entry->tls != url->tls || entry->h2 != url->h2 || strcasecmp(entry->authority, url->authority))) {
            p = &entry->next;
            continue;
        }
        *p = entry->next;
        --client->count;
        if (stale) {
            dispose(entry);
            continue;
        }
        Connection *c = &entry->connection;
        c->reusable = false;
        c->done = false;
        c->owner = NULL;
        c->state = HEADERS;
        c->remaining = 0;
        return entry;
    }
    if (url->tls && !client->tls) {
        if (!client->certificates || !(client->tls = i_tls_client(client->certificates))) {
            i_panic("http.live: 'authority' holds no certificate in PEM.");
            return NULL;
        }
    }
    int fd = i_connect(url->host, url->port, 100000);
    if (fd < 0) {
        *problem = strerror(errno);
        return NULL;
    }
    Idle *entry = calloc(1, sizeof *entry);
    if (!entry) abort();
    entry->authority = strdup(url->authority);
    entry->tls = url->tls;
    entry->h2 = url->h2;
    entry->expires = now + 120000;
    Connection *c = &entry->connection;
    c->lock = &i_common;
    i_tcp_init(&c->tcp, fd);
    if (url->tls && !i_tls_start(&c->tcp, client->tls, url->host, !upgrade))
        *problem = i_tls_error();
    else if ((url->h2 || c->tcp.h2) && !upgrade && !http2_start(c))
        *problem = "Cannot start HTTP/2.";
    if (*problem) {
        dispose(entry);
        return NULL;
    }
    return entry;
}

static void give_back(Client *client, Idle *entry) {
    Connection *c = &entry->connection;
    if (!c->reusable || client->count >= 16 || entry->expires <= i_ticks()) {
        dispose(entry);
        return;
    }
    http_dispose(c->streams);
    c->streams = NULL;
    entry->next = client->idle;
    client->idle = entry;
    ++client->count;
}

// Remove dot segments of a resolved path. Keep empty segments and the
// query intact. Percent-encoded dots and slashes are ordinary data here.
static void normalize(char *path) {
    char *out = path, *in = path;
    while (*in == '/') {
        char *end = in + 1 + strcspn(in + 1, "/?");
        size_t count = (size_t) (end - in);
        bool up = count == 3 && !memcmp(in, "/..", 3);
        if (up || (count == 2 && in[1] == '.')) {
            if (up)
                while (out != path && *--out != '/') {
                }
            if (*end != '/') *out++ = '/';
        } else {
            memmove(out, in, count);
            out += count;
        }
        in = end;
    }
    memmove(out, in, strlen(in) + 1);
}

static bool resolve(Url *url, const char *target, Url *next) {
    const char *scheme = url->tls ? "https" : url->h2 ? "h2c" : "http";
    Wire address = {0};
    if (!strncmp(target, "//", 2))
        print_to(&address, "%s:%s", scheme, target);
    else if (target[strcspn(target, ":/?#")] == ':')
        print_to(&address, "%s", target);
    else {
        print_to(&address, "%s://%s", scheme, url->authority);
        if (*target != '/') {
            size_t n = strcspn(url->path, "?");
            if (*target == '#')
                n = strlen(url->path);
            else if (*target != '?')
                while (n && url->path[n - 1] != '/') --n;
            append(&address, url->path, n);
        }
        print_to(&address, "%s", target);
    }
    bool ok = parse_url(next, (char *) data(&address));
    clear_wire(&address);
    if (!ok) return false;
    if (url->tls && !next->tls) {
        clear_url(next);
        return false;
    }
    normalize(next->path);
    return true;
}

bool http_redirect(Stream *s, Url *url, Url *next) {
    switch (s->status) {
    case 300:
    case 301:
    case 302:
    case 303:
    case 307:
    case 308:
        break;
    default:
        return false;
    }
    char *target = http_header(s->headers, "location");
    bool ok = target && *target && resolve(url, target, next);
    free(target);
    return ok;
}

static I forwarded(I headers, bool get, bool other) {
    I fields = i_array(0, 0);
    for (int64_t i = 0; i < ((Array *) headers)->length; i++) {
        I pair = I_ITEM(headers, i);
        char *name = i_c_string(i_keep(I_FIELD(pair, 0)));
        if (name && strcasecmp(name, "authorization") && strcasecmp(name, "proxy-authorization") &&
            (!other || strcasecmp(name, "cookie")) && (!get || strncasecmp(name, "content-", 8)))
            fields = i_p_array_push(fields, i_keep(pair), NULL);
        free(name);
    }
    i_drop(headers);
    return fields;
}

static bool method_is(I method, const char *name) {
    I expected = i_text(name);
    bool same = i_equal(method, expected);
    i_drop(expected);
    return same;
}

static I request(I handle, I method, I address, I headers, I body, I failed, I action, bool upgrade,
                 Services *services) {
    I_LOCKED;
    Client *client = ((Host *) handle)->pointer;
    char *text = i_c_string(address);
    Url url = {0};
    I result = 0;
    const char *problem = NULL;
    bool has_text = i_is(body, I_STRING);
    I payload = has_text ? i_p_utf8_encode(body, NULL) : body;
    if (!parse_url(&url, text)) {
        problem = "";
        goto done;
    }
    if (!upgrade) {
        char *type = http_header(headers, "content-type");
        if (!type && !i_is(payload, I_FUNCTION) && ((Bytes *) payload)->length)
            add_header(&headers, "Content-Type", has_text ? "text/plain; charset=utf-8" : "application/octet-stream");
        free(type);
        char *coding = http_header(headers, "accept-encoding");
        if (!coding) add_header(&headers, "Accept-Encoding", "gzip, deflate");
        free(coding);
    }
    for (int count = 0;; count++) {
        Idle *entry = borrow(client, &url, upgrade, &problem);
        if (!entry) break;
        Connection *c = &entry->connection;
        Stream *s = http_stream(c, 1);
        s->method = i_keep(method);
        s->url = i_text(url.address);
        s->head = method_is(method, "HEAD");
        s->websocket = upgrade;
        bool sends = i_is(payload, I_FUNCTION) || ((Bytes *) payload)->length;
        if (!(c->session ? http2_request(s, &url, headers, sends)
                         : http1_request(s, &url, headers, payload, upgrade))) {
            problem = "Cannot send the request.";
            dispose(entry);
            break;
        }
        Url next = {0};
        result = http_exchange(c, s, action, payload, upgrade, failed, services, &url, count < 50 ? &next : NULL);
        int status = s->status;
        give_back(client, entry);
        if (!result || !next.address) {
            clear_url(&next);
            break;
        }
        i_drop(result);
        result = 0;
        bool get = (status == 303 && !method_is(method, "HEAD")) ||
                   ((status == 300 || status == 301 || status == 302) && method_is(method, "POST"));
        if (get) {
            i_drop(method);
            method = i_text("GET");
            i_drop(payload);
            payload = i_bytes(0);
        }
        headers = forwarded(headers, get, url.tls != next.tls || strcasecmp(url.authority, next.authority));
        clear_url(&url);
        url = next;
    }
done:
    if (problem && !i_leaving.why)
        result = I_FREELY(i_apply1(i_keep(failed), i_text(problem), i_keep_services(services)));
    clear_url(&url);
    free(text);
    i_drop(handle);
    i_drop(headers);
    i_drop(method);
    i_drop(payload);
    i_drop(action);
    i_drop(failed);
    return result;
}

I i_p_http_request(I client, I method, I url, I headers, I body, I failed, I action, Services *services) {
    return request(client, method, url, headers, body, failed, action, false, services);
}

I i_p_http_dial(I client, I url, I headers, I failed, I action, Services *services) {
    return request(client, i_text("GET"), url, headers, i_bytes(0), failed, action, true, services);
}
