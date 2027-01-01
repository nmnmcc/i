// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <string.h>

static const char base64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
static const char hex[] = "0123456789abcdef";
static const char upper[] = "0123456789ABCDEF";

static int digit(int c) {
    if (c >= '0' && c <= '9') return c - '0';
    if ((c | 32) >= 'a' && (c | 32) <= 'f') return (c | 32) - 'a' + 10;
    return -1;
}

I i_p_base64(I data, Services *s) {
    Bytes *b = (Bytes *) data;
    String *out = (String *) i_string(4 * ((b->length + 2) / 3));
    int64_t j = 0;
    for (int64_t i = 0; i < b->length; i += 3) {
        uint32_t value = (uint32_t) b->bytes[i] << 16;
        if (i + 1 < b->length) value |= b->bytes[i + 1] << 8;
        if (i + 2 < b->length) value |= b->bytes[i + 2];
        out->units[j++] = base64[value >> 18];
        out->units[j++] = base64[(value >> 12) & 63];
        out->units[j++] = i + 1 < b->length ? base64[(value >> 6) & 63] : '=';
        out->units[j++] = i + 2 < b->length ? base64[value & 63] : '=';
    }
    i_drop(data);
    return (I) out;
}

I i_p_from_base64(I encoded, Services *s) {
    String *text = (String *) encoded;
    Bytes *out = (Bytes *) i_bytes(text->length);
    int digits = 0, padding = 0;
    uint32_t group = 0;
    int64_t n = 0;
    for (int64_t i = 0; i < text->length; i++) {
        unsigned c = text->units[i];
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r') continue;
        if (padding && !digits) goto invalid;
        if (c == '=') {
            if (digits < 2) goto invalid;
            padding++;
        } else if (padding || !c || c > 127)
            goto invalid;
        const char *p = c == '=' ? base64 : strchr(base64, c);
        if (!p) goto invalid;
        group = (group << 6) | (unsigned) (p - base64);
        if (++digits == 4) {
            out->bytes[n++] = (uint8_t) (group >> 16);
            if (padding < 2) out->bytes[n++] = (uint8_t) (group >> 8);
            if (padding < 1) out->bytes[n++] = (uint8_t) group;
            digits = 0;
        }
    }
    if (digits) goto invalid;
    out->length = n;
    i_drop(encoded);
    return i_optional((I) out);
invalid:
    i_drop(encoded);
    i_drop((I) out);
    return i_optional(0);
}

I i_p_hex(I data, Services *s) {
    Bytes *b = (Bytes *) data;
    String *text = (String *) i_string(b->length * 2);
    for (int64_t i = 0; i < b->length; i++) {
        text->units[i * 2] = hex[b->bytes[i] >> 4];
        text->units[i * 2 + 1] = hex[b->bytes[i] & 15];
    }
    i_drop(data);
    return (I) text;
}

I i_p_from_hex(I encoded, Services *s) {
    String *text = (String *) encoded;
    if (text->length % 2) {
        i_drop(encoded);
        return i_optional(0);
    }
    Bytes *out = (Bytes *) i_bytes(text->length / 2);
    for (int64_t i = 0; i < text->length; i += 2) {
        int a = digit(text->units[i]), b = digit(text->units[i + 1]);
        if (a < 0 || b < 0) {
            i_drop(encoded);
            i_drop((I) out);
            return i_optional(0);
        }
        out->bytes[i / 2] = (uint8_t) (a * 16 + b);
    }
    i_drop(encoded);
    return i_optional((I) out);
}

I i_p_to_url(I text, Services *s) {
    Bytes *bytes = (Bytes *) i_p_utf8_encode(text, s);
    String *out = (String *) i_string(3 * bytes->length);
    int64_t n = 0;
    for (int64_t i = 0; i < bytes->length; i++) {
        unsigned c = bytes->bytes[i];
        if ((c >= '0' && c <= '9') || ((c | 32) >= 'a' && (c | 32) <= 'z') || (c && strchr("-._~", c)))
            out->units[n++] = c;
        else {
            out->units[n++] = '%';
            out->units[n++] = upper[c >> 4];
            out->units[n++] = upper[c & 15];
        }
    }
    out->length = n;
    i_drop((I) bytes);
    return (I) out;
}

I i_p_from_url(I text, Services *s) {
    Bytes *bytes = (Bytes *) i_p_utf8_encode(text, s);
    int64_t n = 0;
    for (int64_t i = 0; i < bytes->length; i++) {
        unsigned c = bytes->bytes[i];
        if (c == '%') {
            if (i + 2 >= bytes->length) goto invalid;
            int a = digit(bytes->bytes[i + 1]), b = digit(bytes->bytes[i + 2]);
            if (a < 0 || b < 0) goto invalid;
            c = (unsigned) (a * 16 + b);
            i += 2;
        }
        bytes->bytes[n++] = (uint8_t) c;
    }
    bytes->length = n;
    return i_optional((I) bytes);
invalid:
    i_drop((I) bytes);
    return i_optional(0);
}

// A pair of surrogates counts as one character in JSON Schema.
I i_p_characters(I text, Services *s) {
    String *str = (String *) text;
    int64_t count = 0;
    for (int64_t i = 0; i < str->length; i++) {
        count++;
        if ((str->units[i] & 0xfc00) == 0xd800 && i + 1 < str->length && (str->units[i + 1] & 0xfc00) == 0xdc00) i++;
    }
    i_drop(text);
    return i_int(count);
}
