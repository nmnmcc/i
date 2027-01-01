// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <errno.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

// A cursor in the original UTF-16 text gives columns in the same units as strings.at.
// The i module supplies the representation of null, objects and failures.
typedef struct {
    String *text;
    int64_t at;
    I nothing, object, failed;
    Services *services;
} Reader;

static int peek(Reader *r) { return r->at < r->text->length ? r->text->units[r->at] : -1; }

static bool take(Reader *r, int c) {
    if (peek(r) != c) return false;
    r->at++;
    return true;
}

static void space(Reader *r) {
    while (take(r, ' ') || take(r, '\n') || take(r, '\t') || take(r, '\r')) {
    }
}

static bool digit(int c) { return c >= '0' && c <= '9'; }

static I refused(Reader *r, int64_t at, const char *message) {
    int64_t line = 1, column = 1;
    for (int64_t i = 0; i < at; i++) {
        if (r->text->units[i] == '\n') {
            line++;
            column = 1;
        } else
            column++;
    }
    return i_apply3(i_keep(r->failed), i_text(message), i_int(line), i_int(column), i_keep_services(r->services));
}

static I number(Reader *r) {
    int64_t start = r->at;
    take(r, '-');
    if (!digit(peek(r))) return refused(r, r->at, "Expected a digit.");
    if (!take(r, '0'))
        while (digit(peek(r))) r->at++;
    bool integer = true;
    if (take(r, '.')) {
        integer = false;
        if (!digit(peek(r))) return refused(r, r->at, "Expected a digit after the decimal point.");
        while (digit(peek(r))) r->at++;
    }
    if (take(r, 'e') || take(r, 'E')) {
        integer = false;
        if (!take(r, '-')) take(r, '+');
        if (!digit(peek(r))) return refused(r, r->at, "Expected an exponent.");
        while (digit(peek(r))) r->at++;
    }
    int64_t length = r->at - start;
    char *text = malloc((size_t) length + 1);
    if (!text) return i_panic("Out of memory.");
    for (int64_t i = 0; i < length; i++) text[i] = (char) r->text->units[start + i];
    text[length] = 0;
    if (integer) {
        errno = 0;
        int64_t n = strtoll(text, NULL, 10);
        if (!errno) {
            free(text);
            return i_int(n);
        }
    }
    double n = strtod(text, NULL);
    free(text);
    if (!isfinite(n)) return refused(r, start, "The number is outside the range of Float.");
    return i_float(n);
}

static int unit(Reader *r) {
    int c = peek(r);
    if (c < 32) return -1;
    r->at++;
    if (c != '\\') return c;
    c = peek(r);
    if (c < 0) return -1;
    r->at++;
    switch (c) {
    case '"':
    case '/':
    case '\\':
        return c;
    case 't':
        return '\t';
    case 'b':
        return '\b';
    case 'f':
        return '\f';
    case 'n':
        return '\n';
    case 'r':
        return '\r';
    case 'u': {
        int value = 0;
        for (int i = 0; i < 4; i++) {
            int d = peek(r);
            if (digit(d))
                d -= '0';
            else if ((d | 32) >= 'a' && (d | 32) <= 'f')
                d = (d | 32) - 'a' + 10;
            else
                return -1;
            value = 16 * value + d;
            r->at++;
        }
        return value;
    }
    default:
        return -1;
    }
}

static I string(Reader *r, bool key) {
    int64_t start = r->at;
    if (!take(r, '"')) return refused(r, r->at, "Expected a string.");
    I result = i_string(0);
    while (!take(r, '"')) {
        int c = unit(r);
        if (c < 0) {
            i_drop(result);
            return refused(r, r->at, "Invalid string or escape.");
        }
        uint16_t pair[2] = {(uint16_t) c, 0};
        if (c >= 0xd800 && c <= 0xdfff) {
            int next = peek(r) == '"' ? -1 : unit(r);
            if (c >= 0xdc00 || next < 0xdc00 || next > 0xdfff) {
                i_drop(result);
                return refused(r, start + key, "The string is not valid text.");
            }
            pair[1] = (uint16_t) next;
        }
        result = i_append(result, pair, pair[1] ? 2 : 1);
    }
    return result;
}

static I value(Reader *r, int depth) {
    space(r);
    int c = peek(r);
    if (c == '"') return string(r, false);
    if (c == '-' || digit(c)) return number(r);
    if (c == 't' || c == 'f' || c == 'n') {
        const char *name = c == 't' ? "true" : c == 'f' ? "false" : "null";
        while (*name)
            if (!take(r, *name++)) return refused(r, r->at, "Invalid literal.");
        return c == 'n' ? i_keep(r->nothing) : i_bool(c == 't');
    }
    if (c != '[' && c != '{') return refused(r, r->at, "Expected a JSON value.");
    if (depth >= 512) return refused(r, r->at, "JSON contains more than 512 nested arrays or objects.");
    r->at++;
    space(r);
    bool object = c == '{';
    int end = object ? '}' : ']';
    I keys = object ? i_array(0, 0) : 0, items = i_array(0, 0);
    if (!take(r, end))
        for (;;) {
            if (object) {
                space(r);
                I key = string(r, true);
                if (!key) goto failed;
                keys = i_p_array_push(keys, key, NULL);
                space(r);
                if (!take(r, ':')) {
                    refused(r, r->at, "Expected ':' after the name.");
                    goto failed;
                }
            }
            I item = value(r, depth + 1);
            if (!item) goto failed;
            items = i_p_array_push(items, item, NULL);
            space(r);
            if (take(r, end)) break;
            if (!take(r, ',')) {
                refused(r, r->at, "Expected a comma or the end of the value.");
                goto failed;
            }
        }
    if (!object) return items;
    return i_apply2(i_keep(r->object), keys, items, i_keep_services(r->services));
failed:
    if (keys) i_drop(keys);
    i_drop(items);
    return 0;
}

I i_p_json_read(I text, I nothing, I object, I failed, Services *services) {
    Reader r = {(String *) text, 0, nothing, object, failed, services};
    I result = value(&r, 0);
    space(&r);
    if (result && peek(&r) >= 0) {
        i_drop(result);
        result = refused(&r, r.at, "Expected the end of the text.");
    }
    i_drop(text);
    i_drop(nothing);
    i_drop(object);
    i_drop(failed);
    return result;
}

I i_p_json_quote(I text, Services *services) {
    String *s = (String *) text;
    I out = i_text("\"");
    for (int64_t i = 0; i < s->length; i++) {
        uint16_t c = s->units[i];
        const char *escaped = c == '"'    ? "\\\""
                              : c == '\\' ? "\\\\"
                              : c == '\b' ? "\\b"
                              : c == '\f' ? "\\f"
                              : c == '\n' ? "\\n"
                              : c == '\r' ? "\\r"
                              : c == '\t' ? "\\t"
                                          : NULL;
        if (escaped)
            out = i_append_ascii(out, escaped);
        else if (c < 32) {
            char escape[8];
            snprintf(escape, sizeof(escape), "\\u%04X", c);
            out = i_append_ascii(out, escape);
        } else if ((c & 0xfc00) == 0xd800 && i + 1 < s->length && (s->units[i + 1] & 0xfc00) == 0xdc00) {
            out = i_append(out, s->units + i, 2);
            i++;
        } else {
            if (c >= 0xd800 && c <= 0xdfff) c = 0xfffd;
            out = i_append(out, &c, 1);
        }
    }
    i_drop(text);
    return i_append_ascii(out, "\"");
}

I i_p_json_float(I number, Services *services) {
    double n = i_to_float(number);
    i_drop(number);
    if (!isfinite(n))
        return i_panic("json.stringify: JSON has no %s.", isnan(n) ? "NaN" : n < 0 ? "-Infinity" : "Infinity");
    char text[32];
    i_float_text(n, text);
    char *exp = strchr(text, 'e');
    if (exp) {
        int power = atoi(exp + 1);
        if (exp - text >= 2 && !strncmp(exp - 2, ".0", 2)) exp -= 2;
        snprintf(exp, sizeof(text) - (exp - text), "E%+03d", power);
    }
    return i_text(text);
}
