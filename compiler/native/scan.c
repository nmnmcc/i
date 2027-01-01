// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"
#include <ctype.h>
#include <math.h>

static bool lower(char c) { return c >= 'a' && c <= 'z'; }

static bool upper(char c) { return c >= 'A' && c <= 'Z'; }

static bool digit(char c) { return c >= '0' && c <= '9'; }

static bool word(char c) { return lower(c) || upper(c) || digit(c) || c == '_'; }

static uint32_t point(Text *p, Place place) {
    unsigned char first = *(*p)++;
    if (first < 128) return first;
    if (first < 194 || first > 244) error(place, "3.1", "Invalid UTF-8.");
    int n = first < 224 ? 1 : first < 240 ? 2 : 3;
    uint32_t c = first & (63 >> n);
    for (int i = 0; i < n; i++) {
        if ((**p & 192) != 128) error(place, "3.1", "Invalid UTF-8.");
        c = (c << 6) | (*(*p)++ & 63);
    }
    if ((n == 2 && c < 2048) || (n == 3 && c < 65536) || (c >= 0xd800 && c <= 0xdfff) || c > 0x10ffff)
        error(place, "3.1", "Invalid UTF-8.");
    return c;
}

uint32_t string_point(Text *cursor, Place at) {
    Text p = *cursor;
    uint32_t c = point(&p, at);
    if (c < 32 && c != '\t') error(at, "3.3", "Escape this control character.");
    if (c == '\\') {
        c = *p++;
        switch (c) {
        case 't':
            c = '\t';
            break;
        case 'n':
            c = '\n';
            break;
        case 'r':
            c = '\r';
            break;
        case '\\':
        case '"':
            break;
        case 'u': {
            if (*p++ != '{') error(at, "3.3", "Expected '{' after '\\u'.");
            Text start = p;
            c = 0;
            while (isxdigit((unsigned char) *p)) {
                char d = *p++;
                if (p - start > 6) error(at, "3.3", "A Unicode escape has at most six digits.");
                c = c * 16 + (digit(d) ? d - '0' : (d | 32) - 'a' + 10);
            }
            if (p == start || *p++ != '}' || c > 0x10ffff) error(at, "3.3", "Invalid Unicode escape.");
            break;
        }
        default:
            error(at, "3.3", "Unknown escape sequence.");
        }
    }
    *cursor = p;
    return c;
}

Units unescape(Token token) {
    Units result = {0};
    Text p = token.text + 1;
    while (*p && *p != '"') {
        uint32_t c = string_point(&p, token.at);
        if (c >= 65536) {
            c -= 65536;
            push(result, 0xd800 + (c >> 10));
            c = 0xdc00 + (c & 1023);
        }
        push(result, c);
    }
    return result;
}

static bool pair(Text p) {
    static const Text pairs[] = {"..", "->", "<-", "|>", "<=", ">=", "==", "!=", "&&", "||", "<>", NULL};
    for (int i = 0; pairs[i]; i++)
        if (!strncmp(p, pairs[i], 2)) return true;
    return false;
}

Text quoted(Text start, Text end) {
    Buffer b = {0};
    writef(&b, "\"");
    for (Text p = start; p < end; p++) {
        unsigned c = (unsigned char) *p;
        if (c == '\r' && p + 1 < end && p[1] == '\n') continue;
        if (c == '"' || c == '\\')
            writef(&b, "\\%c", c);
        else if (c < 32)
            writef(&b, "\\u{%x}", c);
        else
            writef(&b, "%c", c);
    }
    writef(&b, "\"");
    return b.data;
}

static Tokens lex(Text file, Text source, bool layout, bool partial) {
    Tokens out = {0};
    VECTOR(int) stack = {0};
    Place here = {file, 1, 1};
    Text p = source;
    if (!strncmp(p, "\xef\xbb\xbf", 3)) p += 3;
    // Validate the bytes before looking at syntax. Report the first invalid character
    // even inside a comment, a string or a token that is itself incomplete.
    Place at = here;
    for (Text q = p; *q;) {
        if (*q == '\n') {
            at.line++;
            at.column = 1;
            q++;
        } else
            at.column += point(&q, at) > 65535 ? 2 : 1;
    }
    Token previous = {0};
    while (*p) {
        char c = *p;
        if (c == ' ' || c == '\t') {
            p++;
            here.column++;
            continue;
        }
        if (c == '\r' && p[1] == '\n') {
            p++;
            continue;
        }
        if (c == '\n') {
            p++;
            here.line++;
            here.column = 1;
            continue;
        }
        if (c == '/' && p[1] == '/') {
            Text start = p;
            while (*p && *p != '\n') point(&p, here);
            if (layout) {
                Text end = p;
                while (end > start && strchr(" \r\t", end[-1])) end--;
                Token comment = {.kind = COMMENT, .at = here, .text = copy(start, end - start)};
                push(out, comment);
            }
            continue;
        }
        Text start = p;
        Kind kind = SYMBOL;
        if (upper(c) || c == '#') {
            if (!partial && c == '#' && !upper(p[1])) error(here, "3.2", "Expected an uppercase letter after '#'.");
            ++p;
            while (word(*p)) {
                if (*p == '_') error(here, "3.2", "A type name cannot contain '_'.");
                ++p;
            }
            kind = TYPE;
        } else if (lower(c) || c == '_') {
            if (c == '_' && word(p[1]) && !lower(p[1])) error(here, "3.2", "Expected a lowercase letter after '_'.");
            while (word(*p)) {
                if (upper(*p)) error(here, "3.2", "A value name cannot contain an uppercase letter.");
                ++p;
            }
            kind = c == '_' ? IGNORED : NAME;
        } else if (digit(c)) {
            kind = INT;
            while (digit(*p)) ++p;
            if (*p == '.' && digit(p[1]) && !same(previous.text, ".")) {
                kind = FLOAT;
                ++p;
                while (digit(*p)) ++p;
                if (*p == 'e') {
                    ++p;
                    if (*p == '-') ++p;
                    if (!digit(*p)) error(here, "3.2", "Expected an exponent.");
                    while (digit(*p)) ++p;
                }
                if (!isfinite(strtod(start, NULL))) error(here, "3.2", "Float out of range.");
            }
            if (word(*p)) error(here, "3.2", "A name cannot immediately follow a number.");
        } else if (c == '"') {
            kind = STRING;
            ++p;
            while (*p != '"') {
                if (*p == '\\') ++p;
                if (!*p || *p == '\r' || *p == '\n') error(here, "3.3", "Unterminated string.");
                ++p;
            }
            ++p;
        } else if (pair(p))
            p += 2;
        else if (strchr("=:;,.?|&@~(){}[]+-*/%<>", c) || c == 96)
            ++p;
        else
            error(here, "3.1", "Invalid character.");
        Token t = {here, copy(start, p - start), kind, 0};
        if (kind == STRING) unescape(t);
        Text opens = "([{", closes = ")]}";
        if (!layout && out.len && previous.at.line < here.line &&
            (!stack.len || same(out.items[stack.items[stack.len - 1]].text, "{")) &&
            (previous.kind != SYMBOL || strchr(closes, previous.text[0])) &&
            (kind != SYMBOL || strchr(opens, c) || c == '@' || c == '~' || c == 96)) {
            Token separator = {.at = here, .text = ";"};
            push(out, separator);
        }
        if (kind == SYMBOL && strchr(opens, c)) push(stack, out.len);
        if (kind == SYMBOL && strchr(closes, c)) {
            // An editor often sees an unfinished argument list. Keep the
            // bracket pairs that still have an unambiguous closing token.
            if (partial)
                while (stack.len && strchr(opens, out.items[stack.items[stack.len - 1]].text[0]) - opens !=
                                        strchr(closes, c) - closes)
                    out.items[stack.items[--stack.len]].close = out.len;
            if (stack.len) {
                Token *open = &out.items[stack.items[--stack.len]];
                if (strchr(opens, open->text[0]) - opens != strchr(closes, c) - closes)
                    error(here, "3.5", "Mismatched brackets.");
                open->close = out.len;
            } else if (!partial)
                error(here, "3.5", "Unmatched closing bracket.");
        }
        push(out, t);
        previous = t;
        while (start < p) here.column += point(&start, here) > 65535 ? 2 : 1;
    }
    if (partial)
        while (stack.len) out.items[stack.items[--stack.len]].close = out.len;
    if (stack.len) error(out.items[stack.items[stack.len - 1]].at, "3.5", "Unclosed bracket.");
    Token end = {.at = here, .kind = END, .text = ""};
    push(out, end);
    return out;
}

Tokens scan(Text file, Text source) { return lex(file, source, false, false); }

Tokens written(Text file, Text source) { return lex(file, source, true, false); }

Tokens partial_tokens(Text file, Text source) { return lex(file, source, false, true); }
