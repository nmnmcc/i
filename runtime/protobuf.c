// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <string.h>

static int64_t integer(I value) {
    int64_t n = i_to_int(value);
    i_drop(value);
    return n;
}

static int put(uint8_t *buffer, uint64_t n) {
    int count = 0;
    for (; n >= 128; n >>= 7) buffer[count++] = (uint8_t) (n | 128);
    buffer[count++] = (uint8_t) n;
    return count;
}

I i_p_varint(I value, Services *s) {
    uint8_t buffer[10];
    int n = put(buffer, (uint64_t) integer(value));
    Bytes *out = (Bytes *) i_bytes(n);
    memcpy(out->bytes, buffer, (size_t) n);
    return (I) out;
}

static I fixed(I value, int size) {
    uint64_t n = (uint64_t) integer(value);
    Bytes *out = (Bytes *) i_bytes(size);
    for (int i = 0; i < size; i++, n >>= 8) out->bytes[i] = (uint8_t) n;
    return (I) out;
}

I i_p_four_bytes(I value, Services *s) { return fixed(value, 4); }

I i_p_eight_bytes(I value, Services *s) { return fixed(value, 8); }

I i_p_tagged(I field, I kind, I content, Services *s) {
    uint64_t k = integer(kind);
    Bytes *data = (Bytes *) content;
    uint8_t head[20];
    int n = put(head, ((uint64_t) integer(field) << 3) | k);
    if (k == 2) n += put(head + n, (uint64_t) data->length);
    Bytes *out = (Bytes *) i_bytes(n + data->length);
    memcpy(out->bytes, head, (size_t) n);
    memcpy(out->bytes + n, data->bytes, (size_t) data->length);
    i_drop(content);
    return (I) out;
}

I i_p_zero_bytes(I content, Services *s) {
    Bytes *data = (Bytes *) content;
    int64_t i = 0;
    while (i < data->length && !data->bytes[i]) i++;
    bool zero = i == data->length;
    i_drop(content);
    return i_bool(zero);
}

I i_p_zigzag(I value, Services *s) {
    int64_t n = integer(value);
    return i_int((int64_t) (((uint64_t) n << 1) ^ (uint64_t) -(n < 0)));
}

I i_p_unzigzag(I value, Services *s) {
    uint64_t n = integer(value);
    return i_int((int64_t) (n >> 1) ^ -(int64_t) (n & 1));
}

I i_p_as_i32(I value, Services *s) { return i_int((int32_t) integer(value)); }

I i_p_as_u32(I value, Services *s) { return i_int((uint32_t) integer(value)); }

I i_p_float_bits(I value, Services *s) {
    double number = i_to_float(value);
    i_drop(value);
    int64_t bits;
    memcpy(&bits, &number, 8);
    return i_int(bits);
}

I i_p_from_bits(I value, Services *s) {
    int64_t bits = integer(value);
    double number;
    memcpy(&number, &bits, 8);
    return i_float(number);
}

I i_p_small_bits(I value, Services *s) {
    float number = (float) i_to_float(value);
    i_drop(value);
    uint32_t bits;
    memcpy(&bits, &number, 4);
    return i_int(bits);
}

I i_p_from_small_bits(I value, Services *s) {
    uint32_t bits = (uint32_t) integer(value);
    float number;
    memcpy(&number, &bits, 4);
    return i_float(number);
}

typedef struct {
    const uint8_t *data;
    size_t at, end;
    const char *error;
} Cursor;

static const uint8_t *take(Cursor *c, uint64_t n) {
    if (c->error) return NULL;
    if (n > c->end - c->at) {
        c->error = "The message ends too early.";
        return NULL;
    }
    const uint8_t *bytes = c->data + c->at;
    c->at += n;
    return bytes;
}

static uint64_t varint(Cursor *c) {
    uint64_t n = 0;
    for (int shift = 0; shift < 64; shift += 7) {
        const uint8_t *p = take(c, 1);
        if (!p) return 0;
        n |= (uint64_t) (*p & 127) << shift;
        if (*p < 128) return n;
    }
    c->error = "A number is too long.";
    return 0;
}

static uint32_t tag(Cursor *c) {
    uint64_t n = varint(c);
    if (!c->error && (n < 8 || n > UINT32_MAX)) c->error = "A field has a number that is not one.";
    return (uint32_t) n;
}

static int64_t number(Cursor *c, int kind) {
    if (kind == 0) return (int64_t) varint(c);
    if (kind != 1 && kind != 5) {
        c->error = "A field has a kind that is not one.";
        return 0;
    }
    int width = kind == 1 ? 8 : 4;
    const uint8_t *p = take(c, width);
    if (!p) return 0;
    uint64_t n = 0;
    while (width) n = (n << 8) | p[--width];
    return (int64_t) n;
}

static void skip_group(Cursor *c, uint32_t field, int depth) {
    if (depth > 100) {
        c->error = "The message has too many levels.";
        return;
    }
    while (!c->error) {
        uint32_t t = tag(c);
        if (c->error) return;
        switch (t & 7) {
        case 4:
            if (t >> 3 != field) c->error = "A group ends that has not begun.";
            return;
        case 3:
            skip_group(c, t >> 3, depth + 1);
            break;
        case 2:
            take(c, varint(c));
            break;
        default:
            number(c, t & 7);
            break;
        }
    }
}

enum { NUMBER, CONTENT, NUMBERS, CONTENTS, POSITION };

static I occurrence(void) {
    I result = i_set(i_shape(0, "", 5, 0, NULL));
    I_FIELD(result, NUMBER) = i_int(0);
    I_FIELD(result, CONTENT) = i_bytes(0);
    I_FIELD(result, NUMBERS) = i_array(0, 0);
    I_FIELD(result, CONTENTS) = i_array(0, 0);
    I_FIELD(result, POSITION) = i_int(0);
    return result;
}

static void replace(I row, int field, I value) {
    i_drop(I_FIELD(row, field));
    I_FIELD(row, field) = value;
}

I i_p_find_fields(I message, I numbers, I kinds, I repeated, Services *s) {
    Bytes *bytes = (Bytes *) message;
    Cursor c = {.data = bytes->bytes, .end = (size_t) bytes->length};
    int64_t size = ((Array *) numbers)->length;
    I fields = i_array(size, size);
    for (int64_t i = 0; i < size; i++) I_ITEM(fields, i) = occurrence();
    while (!c.error && c.at < c.end) {
        uint32_t t = tag(&c);
        if (c.error) break;
        int kind = t & 7;
        if (kind == 3) {
            skip_group(&c, t >> 3, 1);
            continue;
        }
        int64_t n = kind == 2 ? 0 : number(&c, kind);
        uint64_t length = kind == 2 ? varint(&c) : 0;
        const uint8_t *content = take(&c, length);
        if (!content) break;
        int64_t i = 0;
        while (i < size && i_to_int(I_ITEM(numbers, i)) != (t >> 3)) i++;
        if (i == size) continue;
        I field = I_ITEM(fields, i);
        int expected = (int) i_to_int(I_ITEM(kinds, i));
        bool many = I_ITEM(repeated, i) == i_true;
        if (kind == expected) {
            I item;
            if (kind == 2) {
                Bytes *data = (Bytes *) i_bytes(length);
                memcpy(data->bytes, content, length);
                item = (I) data;
            } else
                item = i_int(n);
            replace(field, kind == 2 ? CONTENT : NUMBER, item);
            replace(field, POSITION, i_int(c.at));
            if (many) {
                I *items = &I_FIELD(field, kind == 2 ? CONTENTS : NUMBERS);
                *items = i_p_array_push(*items, i_keep(item), NULL);
            }
        } else if (kind == 2 && many) {
            replace(field, POSITION, i_int(c.at));
            Cursor packed = {.data = content, .end = length};
            I *items = &I_FIELD(field, NUMBERS);
            while (!packed.error && packed.at < packed.end)
                *items = i_p_array_push(*items, i_int(number(&packed, expected)), NULL);
            c.error = packed.error;
        }
    }
    i_drop(message);
    i_drop(numbers);
    i_drop(kinds);
    i_drop(repeated);
    I result = i_set(i_shape(0, "", 2, 0, NULL));
    I_FIELD(result, 0) = i_text(c.error ? c.error : "");
    I_FIELD(result, 1) = fields;
    return result;
}
