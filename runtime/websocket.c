// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "http.h"
#include <openssl/evp.h>
#include <openssl/rand.h>

static bool accept_key(Stream *s, const char *key) {
    unsigned char digest[EVP_MAX_MD_SIZE];
    unsigned count = 0;
    Wire challenge = {0};
    print_to(&challenge, "%s258EAFA5-E914-47DA-95CA-C5AB0DC85B11", key);
    bool ok = EVP_Digest(data(&challenge), length(&challenge), digest, &count, EVP_sha1(), NULL) && count == 20;
    clear_wire(&challenge);
    return ok && EVP_EncodeBlock((unsigned char *) s->accept, digest, 20) == 28;
}

bool ws_request(Stream *s) {
    unsigned char nonce[16], key[25];
    if (RAND_bytes(nonce, 16) != 1 || EVP_EncodeBlock(key, nonce, 16) != 24) return false;
    print_to(&s->connection->output,
             "Connection: Upgrade\r\nUpgrade: websocket\r\n"
             "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: %s\r\n",
             key);
    return accept_key(s, (char *) key);
}

bool ws_upgrade(Stream *s, I headers) {
    char *key = http_header(s->headers, "sec-websocket-key");
    char *upgrade = http_header(s->headers, "upgrade"), *version = http_header(s->headers, "sec-websocket-version");
    char *connection = http_header(s->headers, "connection");
    unsigned char nonce[20];
    bool ok = upgrade && !strcasecmp(upgrade, "websocket") && version && !strcmp(version, "13") && connection &&
              strcasestr(connection, "upgrade") && key && strlen(key) == 24 && key[22] == '=' && key[23] == '=' &&
              EVP_DecodeBlock(nonce, (unsigned char *) key, 24) == 18 && accept_key(s, key);
    free(key);
    free(upgrade);
    free(version);
    free(connection);
    return ok;
}

// Add a whole frame without yielding. Cancellation of a sender can then
// interrupt its wait for space, but cannot leave part of a frame on the wire.
static void frame(Stream *s, unsigned op, const uint8_t *source, size_t size) {
    uint8_t header[14] = {128 | op};
    size_t n = 2;
    header[1] = s->masked ? 128 : 0;
    if (size < 126)
        header[1] |= (uint8_t) size;
    else {
        header[1] |= size <= 65535 ? 126 : 127;
        for (int shift = size <= 65535 ? 8 : 56; shift >= 0; shift -= 8) header[n++] = (uint8_t) (size >> shift);
    }
    uint8_t *mask = header + n;
    if (s->masked) {
        if (RAND_bytes(mask, 4) != 1) {
            s->closed = true;
            signal_stream(s);
            return;
        }
        n += 4;
    }
    Wire *out = &s->connection->output;
    append(out, header, n);
    append(out, source, size);
    if (s->masked) {
        uint8_t *payload = out->bytes + out->end - size;
        for (size_t i = 0; i < size; i++) payload[i] ^= mask[i % 4];
    }
    s->last_write = i_ticks();
    notify_io(s->connection);
}

void ws_ping(Stream *s) {
    if (!s->closed && !s->closing) frame(s, 9, NULL, 0);
}

static void close_frame(Stream *s, int status, const uint8_t *reason, size_t size) {
    if (s->closed || s->closing) return;
    uint8_t text[125] = {(uint8_t) (status >> 8), (uint8_t) status};
    if (size > 123) size = 123;
    if (size) memcpy(text + 2, reason, size);
    frame(s, 8, text, size + 2);
    s->closing = true;
    signal_stream(s);
}

void ws_finish(Stream *s) {
    close_frame(s, 1000, NULL, 0);
    if (!s->connection->disconnected && !i_leaving.why) http_flush(s, true);
}

static bool protocol_error(Stream *s, int status) {
    close_frame(s, status, NULL, 0);
    s->closed = true;
    signal_stream(s);
    return true;
}

static bool message(Stream *s, unsigned op, bool last, uint8_t *bytes, size_t n) {
    if (op == 8) {
        if (n == 1) return protocol_error(s, 1002);
        int status = n >= 2 ? (bytes[0] << 8) + bytes[1] : 1005;
        if (!s->goodbye) s->goodbye = i_pair(i_int(status), n > 2 ? i_decode(bytes + 2, n - 2) : i_text(""));
        if (!s->closing) frame(s, 8, bytes, n);
        s->closing = s->closed = true;
        signal_stream(s);
    } else if (op == 9)
        frame(s, 10, bytes, n);
    else if (op == 10)
        return true;
    else {
        if (op == 1 || op == 2) {
            if (s->opcode) return protocol_error(s, 1002);
            s->opcode = (int) op;
        } else if (op != 0 || !s->opcode)
            return protocol_error(s, 1002);
        append(&s->fragments, bytes, n);
        if (last) {
            I value;
            size_t size = length(&s->fragments);
            if (s->opcode == 1) {
                value = i_decode(data(&s->fragments), size);
                Bytes *encoded = (Bytes *) i_p_utf8_encode(i_keep(value), NULL);
                bool valid = (size_t) encoded->length == size && !memcmp(encoded->bytes, data(&s->fragments), size);
                i_drop((I) encoded);
                if (!valid) {
                    i_drop(value);
                    return protocol_error(s, 1007);
                }
            } else {
                value = i_bytes((int64_t) size);
                memcpy(((Bytes *) value)->bytes, data(&s->fragments), size);
            }
            skip(&s->fragments, size);
            s->opcode = 0;
            http_chunk(s, value);
        }
    }
    return true;
}

bool ws_input(Stream *s) {
    Wire *input = &s->connection->input;
    while (!s->closed && length(input) >= 2) {
        uint8_t *head = data(input);
        bool last = head[0] & 128, masked = head[1] & 128;
        unsigned op = head[0] & 15;
        size_t size = head[1] & 127, offset = 2;
        if ((head[0] & 112) || masked == s->masked || (op >= 8 && (!last || size > 125)))
            return protocol_error(s, 1002);
        if (size >= 126) {
            offset += size == 126 ? 2 : 8;
            if (length(input) < offset) break;
            size = 0;
            for (size_t i = 2; i < offset; i++) size = size * 256 + head[i];
            if ((offset == 4 && size < 126) || (offset == 10 && (size <= 65535 || size > INT64_MAX)))
                return protocol_error(s, 1002);
        }
        if (op < 8 && (s->limit < 0 || size + length(&s->fragments) > (uint64_t) s->limit))
            return protocol_error(s, 1009);
        if (masked) offset += 4;
        if (length(input) < offset + size) break;
        uint8_t *bytes = head + offset;
        if (masked)
            for (size_t i = 0; i < size; i++) bytes[i] ^= head[offset - 4 + i % 4];
        if (!message(s, op, last, bytes, size)) return false;
        skip(input, offset + size);
    }
    return true;
}

enum Method { SEND, RECEIVE, IS_OPEN, CLOSE, CLOSED };

static I operate(Stream *s, enum Method method, I args) {
    I_HOLDS(s->lock);
    bool open = !s->closed && !s->closing && !s->ended;
    I result = i_unit;
    switch (method) {
    case SEND:
        if (open) {
            I part = I_FIELD(args, 0);
            Bytes *bytes = (Bytes *) bytes_of(part);
            frame(s, i_is(part, I_STRING) ? 1 : 2, bytes->bytes, (size_t) bytes->length);
            i_drop((I) bytes);
            if (!http_flush(s, false) && i_leaving.why) result = 0;
        }
        break;
    case RECEIVE:
        while (!s->first && !s->closing && !s->closed && !s->ended)
            if (!wait_for(s)) break;
        result = i_leaving.why ? 0 : i_optional(http_next(s));
        break;
    case IS_OPEN:
        result = i_bool(open);
        break;
    case CLOSE:
        if (open) {
            Bytes *reason = (Bytes *) i_p_utf8_encode(i_keep(I_FIELD(args, 1)), NULL);
            close_frame(s, (int) i_to_int(I_FIELD(args, 0)), reason->bytes, (size_t) reason->length);
            i_drop((I) reason);
            if (!http_flush(s, true) && i_leaving.why) result = 0;
        }
        break;
    case CLOSED:
        result = i_optional(s->goodbye ? i_keep(i_shared(s->goodbye)) : 0);
        break;
    }
    return result;
}

static I operation(I self, I args, I b, I c, I d, Services *services, Sites sites) {
    I result = operate(((Host *) I_CAPTURED(self, 0))->pointer, (enum Method) i_to_int(I_CAPTURED(self, 1)), args);
    i_drop(args);
    i_drop(self);
    i_drop_services(services);
    return result;
}

I i_p_http_wrap(I raw, I limit, Services *services) {
    Stream *s = http_handle(raw) ? ((Host *) raw)->pointer : NULL;
    I result;
    if (!s || !s->websocket)
        result = i_panic("http.from_websocket: expected a WebSocket.");
    else {
        s->limit = i_to_int(limit);
        static const Code code = {NULL, operation, -1, 2, "WebSocket"};
        result = i_set(i_shape(0, NULL, 5, 0, NULL));
        for (int k = 0; k < 5; k++) {
            I fn = i_function(&code);
            I_CAPTURED(fn, 0) = i_keep(raw);
            I_CAPTURED(fn, 1) = i_int(k);
            I_FIELD(result, k) = fn;
        }
    }
    i_drop(limit);
    i_drop(raw);
    return result;
}
