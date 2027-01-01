// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <string.h>

// Clip both ends without computing start + count, which can overflow.
static int64_t range(int64_t length, I first, I count, int64_t *start) {
    int64_t from = i_to_int(first), n = i_to_int(count);
    i_drop(first);
    i_drop(count);
    if (n < 0) n = 0;
    if (from < 0) {
        n += from;
        from = 0;
    }
    if (from > length) from = length;
    *start = from;
    return n < 0 ? 0 : n > length - from ? length - from : n;
}

I i_p_array_slice(I items, I first, I count, Services *s) {
    Array *a = (Array *) items;
    int64_t start, n = range(a->length, first, count, &start);
    if (n == a->length) return items;
    I result = i_array(n, n);
    for (int64_t j = 0; j < n; j++) I_ITEM(result, j) = i_keep(a->items[start + j]);
    i_drop(items);
    return result;
}

I i_p_string_slice(I text, I first, I count, Services *s) {
    String *a = (String *) text;
    int64_t start, n = range(a->length, first, count, &start);
    if (n == a->length) return text;
    I result = i_string(n);
    memcpy(((String *) result)->units, a->units + start, sizeof(uint16_t) * n);
    i_drop(text);
    return result;
}

I i_p_string_of_codes(I codes, Services *s) {
    Array *a = (Array *) codes;
    String *result = (String *) i_string(a->length);
    for (int64_t i = 0; i < a->length; i++) {
        int64_t c = i_to_int(a->items[i]);
        if (c < 0 || c > 65535) {
            i_drop(codes);
            i_drop((I) result);
            return i_panic("strings.from_codes: %lld is not the code of a character.", (long long) c);
        }
        result->units[i] = (uint16_t) c;
    }
    i_drop(codes);
    return (I) result;
}

I i_p_string_join(I items, I separator, Services *s) {
    Array *a = (Array *) items;
    String *sep = (String *) separator;
    I result = i_string(0);
    for (int64_t j = 0; j < a->length; j++) {
        if (j) result = i_append(result, sep->units, sep->length);
        String *text = (String *) a->items[j];
        result = i_append(result, text->units, text->length);
    }
    i_drop(items);
    i_drop(separator);
    return result;
}

I i_p_array_init(I count, I make, Services *s) {
    int64_t n = i_to_int(count);
    i_drop(count);
    if (n < 0 || n > INT32_MAX) {
        i_drop(make);
        return i_panic("arrays.init: an array cannot have %lld elements.", (long long) n);
    }
    Array *out = (Array *) i_array(0, n);
    for (int64_t i = 0; i < n; i++) {
        I value = i_apply1(i_keep(make), i_int(i), i_keep_services(s));
        if (!value) {
            i_drop((I) out);
            i_drop(make);
            return 0;
        }
        out->items[out->length++] = value;
    }
    i_drop(make);
    return (I) out;
}

I i_p_array_filter(I items, I keep, Services *s) {
    Array *a = (Array *) items;
    Array *out = (Array *) i_array(0, a->length);
    for (int64_t i = 0; i < a->length; i++) {
        I value = i_apply1(i_keep(keep), i_keep(a->items[i]), i_keep_services(s));
        if (!value) {
            i_drop((I) out);
            out = NULL;
            break;
        }
        if (value == i_true) out->items[out->length++] = i_keep(a->items[i]);
        i_drop(value);
    }
    i_drop(keep);
    i_drop(items);
    return (I) out;
}

static I fold(I items, I state, I step, Services *s, bool scan) {
    Array *a = (Array *) items;
    Array *out = scan ? (Array *) i_array(0, a->length + 1) : NULL;
    if (scan) out->items[out->length++] = i_keep(state);
    for (int64_t i = 0; i < a->length; i++) {
        state = i_apply2(i_keep(step), state, i_keep(a->items[i]), i_keep_services(s));
        if (!state) break;
        if (scan) out->items[out->length++] = i_keep(state);
    }
    i_drop(items);
    i_drop(step);
    if (!scan) return state;
    if (!state) {
        i_drop((I) out);
        return 0;
    }
    i_drop(state);
    return (I) out;
}

I i_p_array_fold(I items, I state, I step, Services *s) { return fold(items, state, step, s, false); }

I i_p_array_scan(I items, I state, I step, Services *s) { return fold(items, state, step, s, true); }

I i_p_array_join(I parts, Services *s) {
    Array *a = (Array *) parts;
    int64_t n = 0;
    for (int64_t i = 0; i < a->length; i++)
        if (__builtin_add_overflow(n, ((Array *) a->items[i])->length, &n)) {
            i_drop(parts);
            return i_panic("arrays.concat: Array too long.");
        }
    Array *out = (Array *) i_array(0, n);
    for (int64_t i = 0; i < a->length; i++) {
        Array *part = (Array *) a->items[i];
        for (int64_t k = 0; k < part->length; k++) out->items[out->length++] = i_keep(part->items[k]);
    }
    i_drop(parts);
    return (I) out;
}

I i_p_array_set(I items, I index, I value, Services *s) {
    Array *a = (Array *) items;
    int64_t n = i_to_int(index);
    if (n < 0 || n >= a->length) {
        i_drop(value);
        return i_no_item(items, index, "arrays.set");
    }
    i_drop(index);
    if (!i_is_unique(items)) {
        Array *other = (Array *) i_array(a->length, a->length);
        for (int64_t i = 0; i < a->length; ++i) other->items[i] = i_keep(a->items[i]);
        i_drop(items);
        a = other;
    }
    i_drop(a->items[n]);
    a->items[n] = value;
    return (I) a;
}

// Stable merge sort. Until the last pass, each element remains owned by the input.
I i_p_array_sort(I items, I order, Services *s) {
    Array *a = (Array *) items;
    int64_t n = a->length;
    I first = i_array(0, n), second = i_array(0, n);
    I *source = a->items, *destination = ((Array *) first)->items;
    for (int64_t width = 1; width < n; width *= 2) {
        for (int64_t i = 0; i < n; i += width * 2) {
            int64_t left = i, mid = i + width < n ? i + width : n, right = mid,
                    limit = mid + width < n ? mid + width : n;
            for (int64_t j = i; j < limit; j++) {
                bool before = right == limit;
                if (!before && left < mid) {
                    I compared =
                        i_apply2(i_keep(order), i_keep(source[left]), i_keep(source[right]), i_keep_services(s));
                    if (!compared) {
                        i_drop(first);
                        i_drop(second);
                        i_drop(items);
                        i_drop(order);
                        return 0;
                    }
                    before = i_to_int(compared) <= 0;
                    i_drop(compared);
                }
                destination[j] = before ? source[left++] : source[right++];
            }
        }
        source = destination;
        destination = source == ((Array *) first)->items ? ((Array *) second)->items : ((Array *) first)->items;
    }
    I result = items;
    if (n >= 2) {
        result = source == ((Array *) first)->items ? first : second;
        ((Array *) result)->length = n;
        for (int64_t i = 0; i < n; i++) i_keep(source[i]);
        i_drop(items);
    }
    if (result != first) i_drop(first);
    if (result != second) i_drop(second);
    i_drop(order);
    return result;
}

I i_p_utf8_decode(I data, Services *s) {
    Bytes *b = (Bytes *) data;
    I text = i_decode(b->bytes, b->length);
    i_drop(data);
    return text;
}

I i_p_bytes_of(I values, Services *s) {
    Array *a = (Array *) values;
    Bytes *b = (Bytes *) i_bytes(a->length);
    for (int64_t i = 0; i < a->length; i++) {
        int64_t x = i_to_int(a->items[i]);
        if (x < 0 || x > 255) {
            i_drop((I) b);
            i_drop(values);
            return i_panic("bytes.from_array: %lld is not a byte.", (long long) x);
        }
        b->bytes[i] = (uint8_t) x;
    }
    i_drop(values);
    return (I) b;
}

I i_p_bytes_to_array(I data, Services *s) {
    Bytes *b = (Bytes *) data;
    I result = i_array(b->length, b->length);
    for (int64_t i = 0; i < b->length; i++) I_ITEM(result, i) = i_int(b->bytes[i]);
    i_drop(data);
    return result;
}

I i_p_bytes_slice(I data, I first, I count, Services *s) {
    Bytes *b = (Bytes *) data;
    int64_t start, n = range(b->length, first, count, &start);
    if (n == b->length) return data;
    Bytes *result = (Bytes *) i_bytes(n);
    memcpy(result->bytes, b->bytes + start, n);
    i_drop(data);
    return (I) result;
}

I i_p_bytes_join(I parts, Services *s) {
    Array *a = (Array *) parts;
    int64_t count = 0;
    for (int64_t i = 0; i < a->length; i++)
        if (__builtin_add_overflow(count, ((Bytes *) a->items[i])->length, &count)) {
            i_drop(parts);
            return i_panic("bytes.concat: Too many bytes.");
        }
    Bytes *out = (Bytes *) i_bytes(count);
    uint8_t *p = out->bytes;
    for (int64_t i = 0; i < a->length; i++) {
        Bytes *b = (Bytes *) a->items[i];
        memcpy(p, b->bytes, b->length);
        p += b->length;
    }
    i_drop(parts);
    return (I) out;
}

I i_p_bytes_find(I data, I value, I from, Services *s) {
    Bytes *b = (Bytes *) data, *part = (Bytes *) value;
    int64_t start = i_to_int(from);
    if (start < 0) start = 0;
    if (start > b->length) start = b->length;
    int64_t found = -1;
    for (int64_t i = start; i <= b->length - part->length; i++) {
        if (!memcmp(b->bytes + i, part->bytes, part->length)) {
            found = i;
            break;
        }
    }
    i_drop(data);
    i_drop(value);
    i_drop(from);
    return i_int(found);
}

I i_p_array_range(I first, I last, Services *services) {
    int64_t a = i_to_int(first), b = i_to_int(last);
    i_drop(first);
    i_drop(last);
    uint64_t n = a < b ? (uint64_t) b - (uint64_t) a : 0;
    if (n > INT32_MAX) return i_panic("arrays.range: an array cannot have %llu elements.", (unsigned long long) n);
    I result = i_array(n, n);
    for (int64_t i = 0; i < (int64_t) n; i++) I_ITEM(result, i) = i_int(a + i);
    return result;
}
