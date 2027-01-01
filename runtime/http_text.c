// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <ctype.h>
#include <stdlib.h>
#include <string.h>

I i_p_http_location(I address, Services *s) {
    static const char hex[] = "0123456789ABCDEF";
    Bytes *b = (Bytes *) i_p_utf8_encode(address, NULL);
    int64_t size = b->length;
    for (int64_t i = 0; i < b->length; i++)
        if (b->bytes[i] <= 32 || b->bytes[i] >= 127) size += 2;
    String *text = (String *) i_string(size);
    int64_t n = 0;
    for (int64_t i = 0; i < b->length; i++) {
        unsigned char c = b->bytes[i];
        if (c > 32 && c < 127)
            text->units[n++] = c;
        else {
            text->units[n++] = '%';
            text->units[n++] = hex[c >> 4];
            text->units[n++] = hex[c & 15];
        }
    }
    i_drop((I) b);
    return (I) text;
}

I i_p_ws_truncated(I reason, Services *s) {
    Bytes *b = (Bytes *) i_p_utf8_encode(reason, NULL);
    size_t length = (size_t) b->length;
    if (length > 123) {
        length = 123;
        while ((b->bytes[length] & 0xc0) == 0x80) length--;
    }
    I text = i_decode(b->bytes, length);
    i_drop((I) b);
    return text;
}

// An unknown charset leaves the bytes intact for the caller.
I i_p_http_text(I data, I type, Services *s) {
    char *content = i_c_string(type), *charset = NULL;
    if (content) {
        for (char *p = content; *p; p++) *p = (char) tolower((unsigned char) *p);
        char *start = strstr(content, "charset=");
        if (start) {
            charset = start + 8;
            charset += strspn(charset, " \t\"");
            charset[strcspn(charset, " \t;\"")] = 0;
        }
    }
    Bytes *b = (Bytes *) data;
    I value = 0;
    if (!charset || !*charset || !strcmp(charset, "utf-8") || !strcmp(charset, "utf8")) {
        int mark = b->length >= 3 && !memcmp(b->bytes, "\xef\xbb\xbf", 3) ? 3 : 0;
        value = i_decode(b->bytes + mark, (size_t) b->length - mark);
    } else if (!strcmp(charset, "iso-8859-1") || !strcmp(charset, "latin1") || !strcmp(charset, "us-ascii")) {
        bool ascii = !strcmp(charset, "us-ascii");
        String *text = (String *) i_string(b->length);
        for (int64_t i = 0; i < b->length; i++) text->units[i] = ascii && b->bytes[i] > 127 ? '?' : b->bytes[i];
        value = (I) text;
    }
    free(content);
    if (!value) return data;
    i_drop(data);
    return value;
}

// Keep incomplete lines as bytes. The boundary between parts may be in the
// middle of a UTF-8 sequence or between a carriage return and a line feed.
typedef struct {
    uint8_t *pending;
    size_t size, room;
    bool bare, returned;
    I action;
} Lines;

static bool end_line(Lines *lines) {
    size_t size = lines->size;
    if (size && lines->pending[size - 1] == '\r') size--;
    I line = size ? i_decode(lines->pending, size) : i_text("");
    lines->size = 0;
    I unit = i_apply1(i_keep(lines->action), line, NULL);
    if (unit) i_drop(unit);
    return unit != 0;
}

static I part(I self, I args, I b, I c, I d, Services *s, Sites sites) {
    Lines *lines = ((Host *) I_CAPTURED(self, 0))->pointer;
    Bytes *bytes = (Bytes *) I_FIELD(args, 0);
    I result = i_unit;
    if (!lines)
        result = i_panic("http.each_line: the body is gone.");
    else
        for (int64_t i = 0; i < bytes->length; i++) {
            unsigned char unit = bytes->bytes[i];
            bool after = lines->returned;
            lines->returned = false;
            if (unit == '\n' && after) continue;
            if (unit == '\n' || (lines->bare && unit == '\r')) {
                lines->returned = unit == '\r';
                if (!end_line(lines)) {
                    result = 0;
                    break;
                }
            } else {
                if (lines->size == lines->room) {
                    lines->room = lines->room ? lines->room * 2 : 256;
                    lines->pending = realloc(lines->pending, lines->room);
                    if (!lines->pending) abort();
                }
                lines->pending[lines->size++] = unit;
            }
        }
    i_drop(args);
    i_drop_services(s);
    i_drop(self);
    return result;
}

I i_p_http_lines(I source, I bare, I action, Services *s) {
    Lines lines = {.bare = i_equal(bare, i_true), .action = action};
    static const Code code = {NULL, part, -1, 1, "line"};
    I ref = i_host(&lines, NULL), feed = i_function(&code);
    I_CAPTURED(feed, 0) = i_keep(ref);
    I result = i_apply1(source, feed, i_keep_services(s));
    ((Host *) ref)->pointer = NULL;
    if (result && lines.size && !end_line(&lines)) {
        i_drop(result);
        result = 0;
    }
    i_drop(ref);
    i_drop(bare);
    i_drop(action);
    free(lines.pending);
    return result;
}
