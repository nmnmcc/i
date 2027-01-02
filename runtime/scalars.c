// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "i.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static size_t size_of(int64_t count, size_t width, size_t header) {
    if (count < 0 || (uint64_t) count > (INT64_MAX - header) / width) {
        fputs("Invalid sequence length.\n", stderr);
        exit(134);
    }
    return header + (size_t) count * width;
}

I i_array(int64_t length, int64_t capacity) {
    if (length < 0 || length > capacity) abort();
    Array *a = i_new(I_ARRAY, size_of(capacity, sizeof(I), sizeof(Array)));
    a->length = length;
    a->capacity = capacity;
    return (I) a;
}

I i_push(I items, I value) {
    Array *a = (Array *) items;
    int64_t n = a->length;
    int64_t capacity = n + n / 2 + 4;
    if (i_can_change(items, value)) {
        if (n == a->capacity) {
            a = i_grow(a, size_of(capacity, sizeof(I), sizeof(Array)));
            a->capacity = capacity;
        }
    } else {
        a = (Array *) i_array(n, capacity);
        for (int64_t i = 0; i < n; ++i) a->items[i] = i_keep(I_ITEM(items, i));
        i_drop(items);
    }
    a->items[a->length++] = value;
    return (I) a;
}

I i_bytes(int64_t length) {
    Bytes *b = i_new(I_BYTES, size_of(length, 1, sizeof(Bytes)));
    b->length = length;
    return (I) b;
}

I i_string(int64_t length) {
    String *s = i_new(I_STRING, size_of(length, sizeof(uint16_t), sizeof(String)));
    s->length = length;
    return (I) s;
}

static String *extend(I text, int64_t count) {
    String *s = (String *) text;
    int64_t n = s->length + count;
    size_t size = size_of(n, sizeof(uint16_t), sizeof(String));
    if (i_is_unique(text)) {
        if (size > i_room(&s->object)) s = i_grow(s, size);
        s->length = n;
    } else {
        String *copy = (String *) i_string(n);
        memcpy(copy->units, s->units, s->length * sizeof(uint16_t));
        i_drop(text);
        s = copy;
    }
    return s;
}

I i_append(I text, const uint16_t *units, int64_t count) {
    String *s = extend(text, count);
    if (count) memcpy(s->units + s->length - count, units, count * sizeof(uint16_t));
    return (I) s;
}

I i_append_ascii(I text, const char *ascii) {
    size_t n = strlen(ascii);
    String *s = extend(text, n);
    for (size_t i = 0; i < n; ++i) s->units[s->length - n + i] = (unsigned char) ascii[i];
    return (I) s;
}

I i_p_concat(I a, I b, Services *s) {
    I result = i_append(a, ((String *) b)->units, ((String *) b)->length);
    i_drop(b);
    return result;
}

// Replace invalid UTF-8 and unpaired UTF-16 surrogates at the host boundary only.
I i_decode(const uint8_t *p, size_t n) {
    const uint8_t *end = p + n;
    String *s = (String *) i_string(n);
    uint16_t *out = s->units;
    while (p < end) {
        uint32_t c = *p++;
        if (c >= 128) {
            int need = c < 194 || c > 244 ? 0 : c < 224 ? 1 : c < 240 ? 2 : 3;
            int lo = c == 224 ? 160 : c == 240 ? 144 : 128;
            int hi = c == 237 ? 159 : c == 244 ? 143 : 191;
            c = need ? c & (63 >> need) : 0xfffd;
            while (need--) {
                if (p == end || *p < lo || *p > hi) {
                    c = 0xfffd;
                    break;
                }
                c = c * 64 + (*p++ & 63);
                lo = 128;
                hi = 191;
            }
        }
        if (c > 65535) {
            c -= 65536;
            *out++ = 0xd800 + (c >> 10);
            c = 0xdc00 + (c & 1023);
        }
        *out++ = c;
    }
    s->length = out - s->units;
    return (I) s;
}

I i_text(const char *text) { return i_decode((const uint8_t *) text, strlen(text)); }

I i_p_utf8_encode(I text, Services *services) {
    String *s = (String *) text;
    Bytes *b = (Bytes *) i_bytes(size_of(s->length, 3, 0));
    uint8_t *out = b->bytes;
    for (int64_t i = 0; i < s->length; ++i) {
        uint32_t c = s->units[i];
        if (c >= 0xd800 && c <= 0xdfff) {
            if (c < 0xdc00 && i + 1 < s->length && (s->units[i + 1] >> 10) == 55)
                c = 65536 + (c - 0xd800) * 1024 + s->units[++i] - 0xdc00;
            else
                c = 0xfffd;
        }
        if (c < 128) {
            *out++ = c;
            continue;
        }
        if (c >= 65536) {
            *out++ = 240 | (c >> 18);
            *out++ = 128 | ((c >> 12) & 63);
        } else if (c >= 2048)
            *out++ = 224 | (c >> 12);
        if (c >= 2048)
            *out++ = 128 | ((c >> 6) & 63);
        else
            *out++ = 192 | (c >> 6);
        *out++ = 128 | (c & 63);
    }
    b->length = out - b->bytes;
    i_drop(text);
    return (I) b;
}

I i_slow_arithmetic(int op, I a, I b) {
    int64_t x = i_to_int(a), y = i_to_int(b), result;
    i_drop(a);
    i_drop(b);
    switch (op) {
    case 0:
        if (!__builtin_add_overflow(x, y, &result)) return i_int(result);
        break;
    case 1:
        if (!__builtin_sub_overflow(x, y, &result)) return i_int(result);
        break;
    case 2:
        if (!__builtin_mul_overflow(x, y, &result)) return i_int(result);
        break;
    default:
        if (!y) return i_panic("Cannot divide an integer by zero.");
        if (x == INT64_MIN && y == -1) {
            if (op == 4) return i_int(0);
            break;
        }
        return i_int(op == 3 ? x / y : x % y);
    }
    return i_panic("Integer overflow.");
}

bool i_no_integer(int operation, int64_t a, int64_t b) {
    i_panic(operation >= 3 && !b ? "Cannot divide an integer by zero." : "Integer overflow.");
    return false;
}

I i_no_item(I index, const char *function) {
    int64_t n = i_to_int(index);
    i_drop(index);
    return i_panic("%s: the index %lld is out of range.", function, (long long) n);
}

I i_no_index(int64_t index, const char *function) {
    return i_panic("%s: the index %lld is out of range.", function, (long long) index);
}

int64_t i_no_places(int64_t places, const char *function) {
    if (places >= 0) return 0;
    return (int64_t) i_panic("math.%s: the number of places must not be negative.", function);
}
