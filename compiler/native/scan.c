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
        error(place, "3.1", "Invalid Unicode scalar value.");
    return c;
}

Units unescape(Token token) {
    Units result = {0};
    Text p = token.text + 1;
    while (*p && *p != '"') {
        uint32_t c = point(&p, token.at);
        if (c < 32 && c != '\t') error(token.at, "3.3", "Escape this control character.");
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
                if (*p++ != '{') error(token.at, "3.3", "Expected '{' after '\\u'.");
                Text start = p;
                c = 0;
                while (isxdigit((unsigned char) *p)) {
                    char d = *p++;
                    if (p - start > 6) error(token.at, "3.3", "A Unicode escape has at most six digits.");
                    c = c * 16 + (digit(d) ? d - '0' : (d | 32) - 'a' + 10);
                }
                if (p == start || *p++ != '}' || c > 0x10ffff) error(token.at, "3.3", "Invalid Unicode escape.");
                break;
            }
            default:
                error(token.at, "3.3", "Unknown escape sequence.");
            }
        }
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

// A divider is recognized before tokenization. Only its name belongs to the i
// grammar. The rest of the line and the lines up to the next divider are data.
static Text region(Text p, Place *here, Tokens *out) {
    Text end = p + strcspn(p, "\r\n");
    Text name = p + 3;
    name += strspn(name, " \t");
    Text stop = name + strcspn(name, "\r\n \t");
    Text start = stop + strspn(stop, " \t");
    Text finish = end;
    while (finish > start && (finish[-1] == ' ' || finish[-1] == '\t')) finish--;
    Place location = *here;
    location.column = (int) (start - p) + 1;
    Text lang = copy(name, stop - name);
    int dots = 0;
    for (Text c = lang; *c; c++) {
        if (*c == '.' && !dots++ && lower(c[1])) continue;
        if (c == lang ? !lower(*c) : !word(*c) || upper(*c)) error(*here, "7.4", "Expected a language name.");
    }
    if (!*lang) error(*here, "7.4", "A divider needs a language.");
    if (*end == '\r') end++;
    if (*end == '\n') {
        end++;
        here->line++;
    }
    Text text = end;
    while (*end && strncmp(end, "---", 3)) {
        Text next = strchr(end, '\n');
        if (!next) {
            end += strlen(end);
            break;
        }
        end = next + 1;
        here->line++;
    }
    Text last = end;
    if (last > text && last[-1] == '\n') last--;
    if (last > text && last[-1] == '\r') last--;
    Text call = fmt("@%s(%s,%s)", lang, quoted(start, finish), quoted(text, last));
    Tokens tokens = scan(here->file, call);
    if (out->len && !same(out->items[out->len - 1].text, ";")) {
        Token separator = {.at = location, .text = ";"};
        push(*out, separator);
    }
    int base = out->len;
    for (int i = 0; i + 1 < tokens.len; i++) {
        Token token = tokens.items[i];
        int column = token.at.column;
        token.at = location;
        if (i && column <= 1 + (int) strlen(lang)) token.at.column = (int) (name - p) + column - 1;
        if (!i) token.external = -1;
        if (token.close) token.close += base;
        push(*out, token);
    }
    return end;
}

// The option of a language is text. Spaces inside it are significant [7.4].
static Text divider(Text line, size_t length) {
    Text name = line + 3 + strspn(line + 3, " \t");
    size_t n = strcspn(name, " \t\r\n");
    Text start = name + n + strspn(name + n, " \t");
    Text end = line + length;
    while (end > start && (end[-1] == ' ' || end[-1] == '\t')) end--;
    return fmt("--- %.*s%s%.*s", (int) n, name, end > start ? " " : "", (int) (end - start), start);
}

static Tokens lex(Text file, Text source, bool layout, bool partial) {
    Tokens out = {0};
    VECTOR(int) stack = {0};
    Place here = {file, 1, 1};
    int external = 0;
    Text p = source;
    if (!strncmp(p, "\xef\xbb\xbf", 3)) p += 3;
    Token previous = {0};
    while (*p) {
        char c = *p;
        if (layout && here.column == 1 && (external || !strncmp(p, "---", 3))) {
            Text end = p + strcspn(p, "\n");
            Text last = end;
            if (last > p && last[-1] == '\r') --last;
            Text line = copy(p, last - p);
            if (!strncmp(line, "---", 3)) {
                line = divider(line, last - p);
                external = !same(line, "--- i");
            }
            Token raw = {.kind = RAW, .text = line, .at = here};
            push(out, raw);
            p = end + (*end == '\n');
            here.line++;
            previous = (Token) {0};
            continue;
        }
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
        if (here.column == 1 && !strncmp(p, "---", 3)) {
            size_t length = strcspn(p, "\r\n");
            Text mark = divider(p, length);
            if (!strncmp(mark, "--- c", 5) && (!mark[5] || mark[5] == ' ' || mark[5] == '\t')) {
                if (stack.len) error(here, "6.1", "A C region belongs at the top level.");
                external = 1;
                Text option = mark + 5;
                while (*(option += strspn(option, " \t"))) {
                    size_t size = strcspn(option, " \t");
                    Text name = copy(option, size);
                    if (same(name, "pure"))
                        external = 2;
                    else if (name[0] == '-' || name[0] == '.' ||
                             strspn(name, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._+-") != size)
                        error(here, "6.1", "Invalid C library name '%s'.", name);
                    else if (index_of(out.libraries, name) < 0)
                        push(out.libraries, name);
                    option += size;
                }
            } else if (same(mark, "--- i")) {
                if (stack.len) error(here, "7.4", "A divider belongs at the top level.");
                external = false;
            } else {
                if (stack.len) error(here, "7.4", "A region belongs at the top level.");
                p = region(p, &here, &out);
                previous = out.items[out.len - 1];
                external = 0;
                continue;
            }
            p += length;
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
        Token t = {here, copy(start, p - start), kind, 0, external};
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
            if (partial) {
                while (stack.len && strchr(opens, out.items[stack.items[stack.len - 1]].text[0]) - opens !=
                                        strchr(closes, c) - closes)
                    out.items[stack.items[--stack.len]].close = out.len;
                if (!stack.len) {
                    push(out, t);
                    here.column++;
                    continue;
                }
            }
            if (!stack.len) error(here, "3.5", "Unmatched closing bracket.");
            Token *open = &out.items[stack.items[--stack.len]];
            if (strchr(opens, open->text[0]) - opens != strchr(closes, c) - closes)
                error(here, "3.5", "Mismatched brackets.");
            open->close = out.len;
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
