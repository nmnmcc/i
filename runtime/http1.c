// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "http.h"
#include <ctype.h>
#include <errno.h>
#include <inttypes.h>

bool http_token(const char *name) {
    if (!*name) return false;
    for (; *name; name++) {
        unsigned char c = *name;
        if (c <= 32 || c >= 127 || strchr("()<>@,;:\\\"/[]?={}", c)) return false;
    }
    return true;
}

static bool valid(const char *text) {
    for (; *text; text++)
        if (((unsigned char) *text < 32 && *text != '\t') || *text == 127) return false;
    return true;
}

static bool number(const char *text, int64_t *value, int radix) {
    if (!isxdigit((unsigned char) *text)) return false;
    errno = 0;
    char *end;
    int64_t result = strtoll(text, &end, radix);
    if (errno || *end || result < 0) return false;
    *value = result;
    return true;
}

void clear_url(Url *url) {
    free(url->host);
    free(url->address);
    free(url->authority);
    free(url->path);
    *url = (Url) {0};
}

bool parse_url(Url *url, const char *text) {
    if (!text || !valid(text) || strpbrk(text, " \t\\")) return false;
    *url = (Url) {0};
    const char *p;
    if (!strncasecmp(text, "http://", 7))
        p = text + 7;
    else if (!strncasecmp(text, "https://", 8)) {
        p = text + 8;
        url->tls = true;
    } else if (!strncasecmp(text, "h2c://", 6)) {
        p = text + 6;
        url->h2 = true;
    } else
        return false;
    size_t n = strcspn(p, "/?#");
    if (!n || n > 1024) return false;
    url->address = strdup(text);
    url->authority = strndup(p, n);
    url->port = url->tls ? 443 : 80;
    if (memchr(p, '@', n)) goto invalid;
    const char *port;
    if (p[0] == '[') {
        const char *end = memchr(p, ']', n);
        if (!end || (end + 1 != p + n && end[1] != ':')) goto invalid;
        port = end + 1;
        url->host = strndup(p + 1, end - p - 1);
    } else {
        port = memchr(p, ':', n);
        if (!port) port = p + n;
        url->host = strndup(p, port - p);
    }
    if (!url->host || !*url->host) goto invalid;
    if (port < p + n) {
        int64_t value;
        if (!number(url->authority + (port - p) + 1, &value, 10) || value < 1 || value > 65535) goto invalid;
        url->port = (int) value;
    }
    p += n;
    size_t size = strcspn(p, "#");
    bool slash = *p != '/';
    url->path = calloc(size + slash + 1, 1);
    if (!url->path) abort();
    if (slash) url->path[0] = '/';
    memcpy(url->path + slash, p, size);
    return true;
invalid:
    clear_url(url);
    return false;
}

char *http_header(I headers, const char *name) {
    for (int64_t i = 0; i < ((Array *) headers)->length; i++) {
        I field = I_ITEM(headers, i);
        char *key = i_c_string(i_keep(I_FIELD(field, 0)));
        bool match = key && !strcasecmp(key, name);
        free(key);
        if (match) return i_c_string(i_keep(I_FIELD(field, 1)));
    }
    return NULL;
}

void add_header(I *headers, const char *name, const char *value) {
    *headers = i_p_array_push(*headers, i_pair(i_text(name), i_text(value)), NULL);
}

static char *trim(char *value) {
    value += strspn(value, " \t");
    size_t n = strlen(value);
    while (n && (value[n - 1] == ' ' || value[n - 1] == '\t')) value[--n] = 0;
    return value;
}

static bool line(Stream *s, char *field, bool trailer) {
    char *sep = strchr(field, ':');
    if (!sep) return false;
    *sep = 0;
    char *value = trim(sep + 1);
    if (!http_token(field) || !valid(value)) return false;
    if (!strcasecmp(field, "content-length") || !strcasecmp(field, "transfer-encoding") || !strcasecmp(field, "host")) {
        if (trailer) return false;
        char *existing = http_header(s->headers, field);
        if (existing) {
            free(existing);
            return false;
        }
    }
    if (is_server(s->connection) && !strcasecmp(field, "sec-websocket-protocol")) {
        while (value) {
            char *next = strchr(value, ',');
            if (next) *next++ = 0;
            add_header(&s->headers, field, trim(value));
            value = next;
        }
    } else
        add_header(trailer ? &s->trailers : &s->headers, field, value);
    return true;
}

static bool start_line(Stream *s, char *first) {
    char *space = strchr(first, ' ');
    if (!space) return false;
    *space++ = 0;
    bool server = is_server(s->connection);
    const char *version = first;
    if (server) {
        char *end = strchr(space, ' ');
        if (!end || end == space || !http_token(first)) return false;
        *end++ = 0;
        if (!valid(space) || strchr(space, '\t')) return false;
        version = end;
        s->method = i_text(first);
        s->head = !strcmp(first, "HEAD");
        s->path = strdup(space);
    } else {
        if (strlen(space) < 3 || (space[3] && space[3] != ' ')) return false;
        space[3] = 0;
        int64_t status;
        if (!number(space, &status, 10) || status < 100 || status > 599) return false;
        s->status = (int) status;
    }
    if (!strcmp(version, "HTTP/1.0"))
        s->connection->close = true;
    else if (strcmp(version, "HTTP/1.1"))
        return false;
    return true;
}

static bool read_headers(Connection *c, char *message) {
    bool server = is_server(c);
    Stream *s = server ? http_stream(c, 1) : c->streams;
    char *next = strstr(message, "\r\n");
    if (!next) return false;
    *next = 0;
    if (!start_line(s, message)) return false;
    for (char *p = next + 2; *p; p = next + 2) {
        next = strstr(p, "\r\n");
        if (!next) return false;
        *next = 0;
        if (!line(s, p, false)) return false;
    }
    if (!server && s->status < 200 && s->status != 101) {
        i_drop(s->headers);
        s->headers = i_array(0, 0);
        return true;
    }
    if (server) {
        s->authority = http_header(s->headers, "host");
        if (!s->authority || !*s->authority || strpbrk(s->authority, " \t/\\?#@")) return false;
        if (s->path[0] == '/' || !strcmp(s->path, "*")) {
            Wire address = {0};
            print_to(&address, "%s://%s%s", c->tcp.tls ? "https" : "http", s->authority, s->path);
            s->url = i_text((char *) data(&address));
            clear_wire(&address);
        } else {
            Url url;
            if (!parse_url(&url, s->path)) return false;
            clear_url(&url);
            s->url = i_text(s->path);
        }
        char *expect = http_header(s->headers, "expect");
        if (expect && !strcasecmp(expect, "100-continue")) print_to(&c->output, "HTTP/1.1 100 Continue\r\n\r\n");
        free(expect);
    }
    char *connection = http_header(s->headers, "connection");
    if (connection && !strcasecmp(connection, "close")) c->close = true;
    free(connection);
    char *size = http_header(s->headers, "content-length");
    char *transfer = http_header(s->headers, "transfer-encoding");
    bool ok = !(size && transfer);
    c->remaining = 0;
    if (size && !number(size, &c->remaining, 10)) ok = false;
    if (transfer && strcasecmp(transfer, "chunked")) ok = false;
    if (!server && s->status == 101) {
        char *accept = http_header(s->headers, "sec-websocket-accept");
        if (!s->websocket || !accept || strcmp(accept, s->accept)) ok = false;
        free(accept);
        c->state = UPGRADED;
        s->masked = true;
    } else if (!server && (s->head || s->status == 204 || s->status == 304)) {
        c->remaining = 0;
        c->state = FIXED;
    } else if (transfer)
        c->state = SIZE;
    else if (!size && !server) {
        c->state = UNTIL_EOF;
        c->close = true;
    } else
        c->state = FIXED;
    free(size);
    free(transfer);
    if (!ok) return false;
    if (c->state == FIXED && !c->remaining) s->complete = true;
    http_begin(s);
    return true;
}

static ssize_t find(Wire *wire, const char *marker, size_t limit) {
    size_t n = strlen(marker);
    for (size_t i = 0; i + n <= length(wire) && i <= limit; i++)
        if (!memcmp(data(wire) + i, marker, n)) return (ssize_t) i;
    return length(wire) > limit ? -2 : -1;
}

// Consume only complete framing. Incomplete lines and the tail of a body
// stay on the connection until the next read. Each delivered chunk owns its bytes.
bool http1_input(Connection *c, bool eof) {
    Wire *w = &c->input;
    for (;;) {
        Stream *s = c->streams;
        if (c->state == HEADERS) {
            ssize_t end = find(w, "\r\n\r\n", 65536);
            if (end < 0) return end == -1 && !eof;
            if (memchr(data(w), 0, (size_t) end + 2)) return false;
            data(w)[end + 2] = 0;
            bool ok = read_headers(c, (char *) data(w));
            skip(w, (size_t) end + 4);
            if (!ok) return false;
            continue;
        }
        if (!s) return false;
        if (c->state == UPGRADED) return ws_input(s);
        if (s->complete) return true;
        if (c->state == SIZE || c->state == TRAILERS) {
            ssize_t n = find(w, "\r\n", 8192);
            if (n < 0) return n == -1 && !eof;
            if (memchr(data(w), 0, (size_t) n)) return false;
            data(w)[n] = 0;
            char *text = (char *) data(w);
            if (c->state == TRAILERS) {
                if (!n)
                    http_done(s);
                else if ((s->field_size += (size_t) n) > 65536 || !line(s, text, true))
                    return false;
            } else {
                char *extension = strchr(text, ';');
                if (extension) *extension = 0;
                if (strspn(text, "0123456789abcdefABCDEF") != strlen(text) || !number(text, &c->remaining, 16))
                    return false;
                c->state = c->remaining ? CONTENT : TRAILERS;
            }
            skip(w, (size_t) n + 2);
        } else if (c->state == AFTER_CONTENT) {
            if (length(w) < 2) return !eof;
            if (memcmp(data(w), "\r\n", 2)) return false;
            skip(w, 2);
            c->state = SIZE;
        } else {
            if (!length(w)) {
                if (eof && c->state == UNTIL_EOF) http_done(s);
                return !eof || s->complete;
            }
            size_t n = length(w);
            if (c->state != UNTIL_EOF && n > (uint64_t) c->remaining) n = (size_t) c->remaining;
            I piece = i_bytes((int64_t) n);
            memcpy(((Bytes *) piece)->bytes, data(w), n);
            skip(w, n);
            http_chunk(s, piece);
            if (c->state != UNTIL_EOF && !(c->remaining -= (int64_t) n)) {
                if (c->state == CONTENT)
                    c->state = AFTER_CONTENT;
                else
                    http_done(s);
            }
        }
    }
}

// The connection chooses its framing. Forwarding a Content-Length or a
// Transfer-Encoding supplied by the application would describe another message.
static void fields(Wire *out, I headers, bool websocket) {
    for (int64_t i = 0; i < ((Array *) headers)->length; i++) {
        I pair = I_ITEM(headers, i);
        char *name = i_c_string(i_keep(I_FIELD(pair, 0))), *value = i_c_string(i_keep(I_FIELD(pair, 1)));
        if (name && value && strcasecmp(name, "connection") && strcasecmp(name, "host") &&
            strcasecmp(name, "transfer-encoding") && strcasecmp(name, "content-length") &&
            strcasecmp(name, "upgrade") &&
            (!websocket || (strcasecmp(name, "sec-websocket-key") && strcasecmp(name, "sec-websocket-version") &&
                            strcasecmp(name, "sec-websocket-accept"))))
            print_to(out, "%s: %s\r\n", name, value);
        free(name);
        free(value);
    }
}

bool http1_request(Stream *s, Url *url, I headers, I payload, bool upgrade) {
    Connection *c = s->connection;
    Wire *out = &c->output;
    char *method = i_c_string(i_keep(s->method));
    if (!method) return false;
    print_to(out, "%s %s HTTP/1.1\r\nHost: %s\r\n", method, url->path, url->authority);
    fields(out, headers, upgrade);
    bool needs_size = !strcmp(method, "POST") || !strcmp(method, "PUT") || !strcmp(method, "PATCH");
    free(method);
    if (upgrade) {
        if (!ws_request(s)) return false;
    } else if (i_is(payload, I_FUNCTION)) {
        s->streaming = true;
        print_to(out, "Transfer-Encoding: chunked\r\n");
    } else {
        int64_t size = ((Bytes *) payload)->length;
        if (needs_size || size) print_to(out, "Content-Length: %" PRId64 "\r\n", size);
    }
    print_to(out, "\r\n");
    return true;
}

static const char *reason(int status) {
    switch (status) {
    case 101:
        return "Switching Protocols";
    case 200:
        return "OK";
    case 201:
        return "Created";
    case 202:
        return "Accepted";
    case 204:
        return "No Content";
    case 301:
        return "Moved Permanently";
    case 302:
        return "Found";
    case 303:
        return "See Other";
    case 304:
        return "Not Modified";
    case 307:
        return "Temporary Redirect";
    case 308:
        return "Permanent Redirect";
    case 400:
        return "Bad Request";
    case 401:
        return "Unauthorized";
    case 403:
        return "Forbidden";
    case 404:
        return "Not Found";
    case 405:
        return "Method Not Allowed";
    case 413:
        return "Content Too Large";
    case 426:
        return "Upgrade Required";
    case 429:
        return "Too Many Requests";
    case 500:
        return "Internal Server Error";
    case 503:
        return "Service Unavailable";
    default:
        return "";
    }
}

bool http1_answer(Stream *s, I headers, int64_t size) {
    Connection *c = s->connection;
    Wire *out = &c->output;
    print_to(out, "HTTP/1.1 %d %s\r\n", s->status, reason(s->status));
    fields(out, headers, s->websocket);
    if (s->websocket) {
        print_to(out, "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n", s->accept);
        c->state = UPGRADED;
    } else {
        if (c->close || c->stopping) print_to(out, "Connection: close\r\n");
        if (s->status != 204 && s->status != 304) {
            if (size < 0)
                print_to(out, "Transfer-Encoding: chunked\r\n");
            else
                print_to(out, "Content-Length: %" PRId64 "\r\n", size);
        }
        s->streaming = size < 0;
    }
    print_to(out, "\r\n");
    return true;
}

bool http1_write(Stream *s, const void *bytes, size_t size, bool last, I trailers) {
    Wire *out = &s->connection->output;
    if (size) {
        if (s->streaming) print_to(out, "%zx\r\n", size);
        append(out, bytes, size);
        if (s->streaming) print_to(out, "\r\n");
    }
    if (last && s->streaming) {
        if (trailers && !empty(trailers)) return false;
        print_to(out, "0\r\n\r\n");
    }
    return true;
}
