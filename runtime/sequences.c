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

// An empty array with room for what 'arrays.init' and 'arrays.map' are about to add.
I i_p_array_room(I count, Services *s) {
    int64_t n = i_to_int(count);
    i_drop(count);
    if (n < 0 || n > INT32_MAX) return i_panic("arrays.init: an array cannot have %lld elements.", (long long) n);
    return i_array(0, n);
}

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
        i_drop(items);
        return i_no_item(index, "arrays.set");
    }
    i_drop(index);
    if (!i_can_change(items, value)) {
        Array *other = (Array *) i_array(a->length, a->length);
        for (int64_t i = 0; i < a->length; ++i) other->items[i] = i_keep(a->items[i]);
        i_drop(items);
        a = other;
    }
    i_drop(a->items[n]);
    a->items[n] = value;
    return (I) a;
}

I i_p_array_insert(I items, I index, I value, Services *s) {
    int64_t n = i_to_int(index), length = ((Array *) items)->length;
    if (n < 0 || n > length) {
        i_drop(value);
        i_drop(items);
        return i_no_item(index, "arrays.insert");
    }
    i_drop(index);
    I result = i_p_array_push(items, value, s);
    if (!result) return 0;
    I *at = ((Array *) result)->items + n;
    memmove(at + 1, at, sizeof(I) * (size_t) (length - n));
    *at = value;
    return result;
}

I i_p_array_remove(I items, I index, Services *s) {
    Array *a = (Array *) items;
    int64_t n = i_to_int(index);
    if (n < 0 || n >= a->length) {
        i_drop(items);
        return i_no_item(index, "arrays.remove");
    }
    i_drop(index);
    int64_t rest = a->length - n - 1;
    if (i_is_unique(items)) {
        I value = a->items[n];
        memmove(a->items + n, a->items + n + 1, sizeof(I) * (size_t) rest);
        a->length--;
        i_drop(value);
        return items;
    }
    Array *other = (Array *) i_array(a->length - 1, a->length - 1);
    for (int64_t i = 0; i < n; i++) other->items[i] = i_keep(a->items[i]);
    for (int64_t i = n; i < n + rest; i++) other->items[i] = i_keep(a->items[i + 1]);
    i_drop(items);
    return (I) other;
}

// ---- Sorting ----

// How to compare two elements: with the function 'by', or without one as 'compare' does.
typedef struct {
    I by;
    bool descending;
    Services *services;
} Order;

typedef enum { IN_ORDER, OUT_OF_ORDER, NO_ORDER } Found; // without an order, a comparison has failed

// Tells whether two neighbors can stay as they are.
static inline Found compare(const Order *order, I a, I b) {
    if (!order->by) return (order->descending ? i_n_order(b, a) : i_n_order(a, b)) <= 0 ? IN_ORDER : OUT_OF_ORDER;
    I compared = i_apply2(i_keep(order->by), i_keep(a), i_keep(b), i_keep_services(order->services));
    return compared ? i_use_int(compared) <= 0 ? IN_ORDER : OUT_OF_ORDER : NO_ORDER;
}

// A stable merge sort. It finishes one half before it begins with the other, so that most of its work is on elements that
// are in the cache. 'spare' has room for half of the elements. After a failure, 'items' still has each element once.
static bool merge_sort(I *items, int64_t n, I *spare, const Order *order) {
    if (n <= 6) {
        for (int64_t i = 1; i < n; i++) {
            I item = items[i];
            int64_t j = i;
            Found found = IN_ORDER;
            while (j > 0 && (found = compare(order, items[j - 1], item)) == OUT_OF_ORDER) {
                items[j] = items[j - 1];
                j--;
            }
            items[j] = item;
            if (found == NO_ORDER) return false;
        }
        return true;
    }
    if (I_UNLIKELY(i_asked) && !i_answer()) return false;
    int64_t half = n / 2;
    if (!merge_sort(items, half, spare, order) || !merge_sort(items + half, n - half, spare, order)) return false;
    Found found = compare(order, items[half - 1], items[half]);
    if (found != OUT_OF_ORDER) return found == IN_ORDER;
    memcpy(spare, items, sizeof(I) * (size_t) half);
    I *left = spare, *left_end = spare + half, *right = items + half, *right_end = items + n, *to = items;
    while (left < left_end && right < right_end) {
        found = compare(order, *left, *right);
        if (found == NO_ORDER) break;
        *to++ = found == IN_ORDER ? *left++ : *right++;
    }
    memcpy(to, left, sizeof(I) * (size_t) (left_end - left));
    return found != NO_ORDER;
}

// Takes the array.
static I sorted(I items, Order order) {
    int64_t n = ((Array *) items)->length;
    if (n < 2) return items;
    if (!i_is_unique(items)) {
        Array *from = (Array *) items, *copy = (Array *) i_array(n, n);
        for (int64_t i = 0; i < n; i++) copy->items[i] = i_keep(from->items[i]);
        i_drop(items);
        items = (I) copy;
    }
    I spare = i_array(0, n / 2);
    bool done = merge_sort(((Array *) items)->items, n, ((Array *) spare)->items, &order);
    i_drop(spare);
    if (done) return items;
    i_drop(items);
    return 0;
}

I i_p_array_sort(I items, I descending, Services *s) {
    return sorted(items, (Order) {.descending = i_use_bool(descending), .services = s});
}

I i_p_array_sort_with(I items, I by, Services *s) {
    I result = sorted(items, (Order) {.by = by, .services = s});
    i_drop(by);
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
