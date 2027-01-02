// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <errno.h>
#include <locale.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wctype.h>
#ifdef __APPLE__
#include <xlocale.h>
#endif

static locale_t locale;

static void find_locale(void) {
    locale = newlocale(LC_CTYPE_MASK, "C.UTF-8", NULL);
    if (!locale) locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", NULL);
    if (!locale) locale = newlocale(LC_CTYPE_MASK, "C", NULL);
}

static locale_t unicode(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, find_locale);
    return locale;
}

static bool space(uint16_t c) {
    return (c >= 9 && c <= 13) || c == 32 || c == 0x85 || c == 0xa0 || c == 0x1680 || (c >= 0x2000 && c <= 0x200a) ||
           c == 0x2028 || c == 0x2029 || c == 0x202f || c == 0x205f || c == 0x3000;
}

static bool line_break(uint16_t c) {
    return c == '\r' || c == '\n' || c == 12 || c == 0x85 || c == 0x2028 || c == 0x2029;
}

static I portion(const String *s, int64_t start, int64_t end) {
    String *out = (String *) i_string(end - start);
    memcpy(out->units, s->units + start, (end - start) * sizeof(uint16_t));
    return (I) out;
}

I i_p_string_at(I value, I index, Services *services) {
    int64_t i = i_to_int(index);
    if (i < 0 || i >= ((String *) value)->length) {
        i_drop(value);
        return i_no_item(index, "strings.at");
    }
    I result = portion((String *) value, i, i + 1);
    i_drop(value);
    i_drop(index);
    return result;
}

I i_p_string_find(I value, I part, I backwards, Services *services) {
    String *t = (String *) value, *p = (String *) part;
    int64_t limit = t->length - p->length, found = -1;
    for (int64_t i = 0; i <= limit; i++) {
        int64_t n = backwards == i_true ? limit - i : i;
        if (!memcmp(t->units + n, p->units, p->length * sizeof(uint16_t))) {
            found = n;
            break;
        }
    }
    i_drop(value);
    i_drop(part);
    i_drop(backwards);
    return i_int(found);
}

static I split(I value, const String *sep, bool words) {
    String *t = (String *) value;
    I result = i_array(0, 0);
    int64_t start = 0;
    for (int64_t i = 0; i < t->length;) {
        bool delimiter =
            sep     ? sep->length <= t->length - i && !memcmp(t->units + i, sep->units, sep->length * sizeof(uint16_t))
            : words ? space(t->units[i])
                    : line_break(t->units[i]);
        if (!delimiter) {
            i++;
            continue;
        }
        if (!words || start < i) result = i_push(result, portion(t, start, i));
        if (sep)
            i += sep->length;
        else if (!words && t->units[i] == '\r' && i + 1 < t->length && t->units[i + 1] == '\n')
            i += 2;
        else
            ++i;
        start = i;
    }
    if (sep || start < t->length) result = i_push(result, portion(t, start, t->length));
    i_drop(value);
    return result;
}

I i_p_split(I value, I sep, Services *s) {
    if (!((String *) sep)->length) {
        i_drop(sep);
        i_drop(value);
        return i_panic("strings.split: the separator is empty.");
    }
    I result = split(value, (String *) sep, false);
    i_drop(sep);
    return result;
}

I i_p_words(I value, Services *s) { return split(value, NULL, true); }

I i_p_lines(I value, Services *s) { return split(value, NULL, false); }

I i_p_trim(I value, I left, I right, Services *s) {
    String *text = (String *) value;
    int64_t first = 0, last = text->length;
    if (left == i_true)
        while (first < last && space(text->units[first])) ++first;
    if (right == i_true)
        while (last > first && space(text->units[last - 1])) --last;
    i_drop(left);
    i_drop(right);
    if (!first && last == text->length) return value;
    I result = portion(text, first, last);
    i_drop(value);
    return result;
}

I i_p_reverse_text(I value, Services *s) {
    String *text = (String *) value, *out = (String *) i_string(text->length);
    int64_t j = 0;
    for (int64_t i = text->length; i > 0;) {
        uint16_t u = text->units[--i];
        if ((u >> 10) == 55 && i > 0 && (text->units[i - 1] >> 10) == 54)
            out->units[j++] = text->units[--i];
        else if ((u >> 11) == 27)
            u = 0xfffd;
        out->units[j++] = u;
    }
    i_drop(value);
    return (I) out;
}

I i_p_case_text(I value, I upper, Services *s) {
    String *text = (String *) value, *out = (String *) i_string(text->length);
    locale_t locale = unicode();
    for (int64_t i = 0; i < text->length; i++) {
        uint32_t u = text->units[i];
        if ((u >> 10) == 54 && i + 1 < text->length && (text->units[i + 1] >> 10) == 55)
            u = 65536 + (u - 0xd800) * 1024 + text->units[i + 1] - 0xdc00;
        uint32_t c = upper == i_true ? towupper_l(u, locale) : towlower_l(u, locale);
        if (u >= 65536) {
            if (c < 65536) c = u;
            out->units[i++] = 0xd800 + ((c - 65536) >> 10);
            c = 0xdc00 + (c & 1023);
        }
        out->units[i] = (uint16_t) c;
    }
    i_drop(value);
    i_drop(upper);
    return (I) out;
}

I i_p_whitespace(I value, Services *s) {
    String *text = (String *) value;
    bool yes = text->length == 1 && space(text->units[0]);
    i_drop(value);
    return i_bool(yes);
}

I i_p_letter(I value, Services *s) {
    String *text = (String *) value;
    bool yes = text->length == 1 && iswalpha_l(text->units[0], unicode());
    i_drop(value);
    return i_bool(yes);
}

// A parsed number is the only element of an array. The library supplies the option constructors.
I i_p_parse_number(I value, I floating, Services *s) {
    String *t = (String *) value;
    char *ascii = malloc(t->length + 1);
    if (!ascii) {
        i_drop(value);
        i_drop(floating);
        return i_panic("Cannot allocate number text.");
    }
    bool valid = t->length > 0;
    for (int64_t i = 0; i < t->length; i++) {
        uint16_t c = t->units[i];
        if (!c || c > 127 || !strchr(floating == i_true ? "0123456789-+.eE" : "0123456789-+", c)) valid = false;
        ascii[i] = (char) c;
    }
    ascii[t->length] = 0;
    Array *result = (Array *) i_array(0, 1);
    if (valid) {
        char *end;
        errno = 0;
        if (floating == i_true) {
            double number = strtod(ascii, &end);
            if (!*end && isfinite(number)) result->items[result->length++] = i_float(number);
        } else {
            int64_t number = strtoll(ascii, &end, 10);
            if (!*end && !errno) result->items[result->length++] = i_int(number);
        }
    }
    free(ascii);
    i_drop(value);
    i_drop(floating);
    return (I) result;
}

I i_p_format(I value, I places, Services *s) {
    int64_t n = i_to_int(places);
    double x = i_to_float(value);
    i_drop(value);
    i_drop(places);
    if (!isfinite(x)) return i_text(isnan(x) ? "NaN" : x < 0 ? "-Infinity" : "Infinity");
    char text[416];
    snprintf(text, sizeof text, "%.*f", (int) (n < 0 ? 0 : n > 99 ? 99 : n), x);
    return i_text(text);
}

I i_p_repeat_text(I text, I count, Services *s) {
    String *a = (String *) text;
    int64_t n = i_to_int(count), length;
    i_drop(count);
    if (__builtin_mul_overflow(n, a->length, &length)) {
        i_drop(text);
        return i_panic("strings.repeat: The string is too long.");
    }
    if (n < 0 || n > INT32_MAX / 2 || length > INT32_MAX / 2) {
        i_drop(text);
        return i_panic("strings.repeat: a string cannot have %lld characters.",
                       (long long) (n < 0 || n > INT32_MAX / 2 ? n : length));
    }
    String *out = (String *) i_string(length);
    if (length)
        for (int64_t i = 0; i < length; i += a->length) memcpy(out->units + i, a->units, a->length * sizeof(uint16_t));
    i_drop(text);
    return (I) out;
}

// The operating system takes zero-terminated strings. Never silently shorten a path at a zero byte.
char *i_c_string(I value) {
    Bytes *data = (Bytes *) i_p_utf8_encode(value, NULL);
    size_t size = (size_t) data->length;
    if (memchr(data->bytes, 0, size)) {
        i_drop((I) data);
        errno = EINVAL;
        return NULL;
    }
    char *result = malloc(size + 1);
    if (result) {
        memcpy(result, data->bytes, size);
        result[size] = 0;
    }
    i_drop((I) data);
    return result;
}

I i_optional(I value) {
    I items = i_array(value ? 1 : 0, 1);
    if (value) I_ITEM(items, 0) = value;
    return items;
}

I i_p_parse_float(I text, Services *s) { return i_p_parse_number(text, i_true, s); }

I i_p_float_fixed(I number, I places, Services *s) {
    int64_t n = i_to_int(places);
    if (n >= 0 && n <= 99) return i_p_format(number, places, s);
    i_drop(number);
    i_drop(places);
    return i_panic("A number cannot have %lld places after the point.", (long long) n);
}

I i_p_find_after(I text, I part, I from, Services *s) {
    String *input = (String *) text, *needle = (String *) part;
    int64_t n = i_to_int(from);
    n = n < 0 ? 0 : n > input->length ? input->length : n;
    int64_t limit = input->length - needle->length;
    while (n <= limit && memcmp(input->units + n, needle->units, needle->length * sizeof(uint16_t))) n++;
    i_drop(text);
    i_drop(part);
    i_drop(from);
    return i_int(n <= limit ? n : -1);
}

static I case_of(I code, bool upper) {
    int64_t n = i_to_int(code);
    i_drop(code);
    if (n < 0 || n > 0x10ffff) return i_panic("%lld is not a code point.", (long long) n);
    if (n >= 0xd800 && n <= 0xdfff) return i_int(n);
    return i_int(upper ? towupper_l(n, unicode()) : towlower_l(n, unicode()));
}

I i_p_unicode_lower(I code, Services *s) { return case_of(code, false); }

I i_p_unicode_upper(I code, Services *s) { return case_of(code, true); }
