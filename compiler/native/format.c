// SPDX-License-Identifier: GPL-3.0-or-later
// The author breaks long lines. First decide which other breaks those imply,
// then set the indentation, spacing and alignment of the resulting lines.
#include "compiler.h"

typedef struct {
    Text text;
    bool blank;
} Note;

typedef VECTOR(Note) Notes;
typedef struct Piece Piece;

struct Piece {
    Text text, after;
    Kind kind;
    Notes above;
    bool starts, blank;
    Piece *prev, *next, *close;
    int line, column;
};

typedef struct {
    Piece *first, *last, *align;
    Text raw, comment, text;
    int indent, pad, closes, gap;
    bool named, moved;
} Line;

typedef VECTOR(Line) Lines;

static bool is(Piece *p, Text text) { return p && same(p->text, text); }

static bool opens(Piece *p) { return p && p->close; }

static bool closes(Piece *p) { return p && p->text && p->kind == SYMBOL && strchr(")]}", p->text[0]); }

static bool value(Piece *p) { return p && (p->kind != SYMBOL || closes(p)); }

static bool separates(Piece *a, Piece *b) {
    return value(a) && (b->kind != SYMBOL || opens(b) || is(b, "@") || is(b, "~") || is(b, "\x60"));
}

static void link_pieces(Piece *a, Piece *b) {
    a->next = b;
    b->prev = a;
}

static Piece *step(Piece *p) { return opens(p) ? p->close : p->next; }

static bool apart(Piece *p) {
    if (p->blank) return true;
    each (i, p->above)
        if (p->above.items[i].blank) return true;
    return false;
}

static void separate(Piece *p) {
    if (!apart(p)) {
        if (p->above.len)
            p->above.items[0].blank = true;
        else
            p->blank = true;
    }
    p->starts = true;
}

static void comma(Piece *last) {
    Piece *p = alloc(sizeof *p);
    p->text = ",";
    p->after = last->after;
    last->after = NULL;
    link_pieces(p, last->next);
    link_pieces(last, p);
}

static void remove_piece(Piece *p) {
    Piece *a = p->prev, *b = p->next;
    if (p->after && a->text && !a->after)
        a->after = p->after;
    else if (p->after)
        push(p->above, ((Note) {.text = p->after}));
    if (p->above.len) {
        each (i, b->above) push(p->above, b->above.items[i]);
        b->above = p->above;
    }
    link_pieces(a, b);
}

// Every statement stands on its own line. Keep ';' where a line break
// would continue the same statement, as before a unary minus [3.4].
static void statements(Piece *first, Piece *end) {
    for (Piece *p = first; p != end; p = step(p))
        if (is(p, ";")) {
            Piece *a = p->prev, *b = p->next;
            bool between = a->text && !is(a, "{") && !is(a, ";") && b != end && !is(b, ";");
            if (between || p->starts || p->after) b->starts = true;
            if (!between || separates(a, b)) remove_piece(p);
        }
}

typedef struct {
    Piece *head, *comma;
    Text path;
    int position;
} Item;

static int by_path(const void *a, const void *b) {
    const Item *x = a, *y = b;
    int order = strcmp(x->path, y->path);
    return order ? order : x->position - y->position;
}

static int alphabetic(const void *a, const void *b) { return strcmp(*(Text *) a, *(Text *) b); }

// Sort imported names without moving the line breaks of the list.
static void sort_names(Piece *open) {
    Names names = {0};
    for (Piece *p = open->next; p != open->close; p = p->next)
        if (p->kind != SYMBOL) push(names, p->text);
    if (names.len < 2) return;
    qsort(names.items, names.len, sizeof(Text), alphabetic);
    int i = 0;
    for (Piece *p = open->next; p != open->close; p = p->next)
        if (p->kind != SYMBOL) p->text = names.items[i++];
}

// Imports are sorted within groups separated by blank lines. Exports keep
// their order, which is also the order of the tests [5.7].
static Piece *header(Piece *open, bool imports) {
    Piece *close = open->close;
    VECTOR(Item) items = {0};
    for (Piece *first = open->next; first != close;) {
        Piece *next = first;
        while (next != close && !is(next, ",")) {
            if (imports && is(next, "(")) sort_names(next);
            next = step(next);
        }
        if (next == close) {
            comma(close->prev);
            next = close->prev;
        }
        Piece *path = next;
        while (path != first && (is(path->prev, "/") || path->prev->kind == NAME)) path = path->prev;
        Buffer name = {0};
        for (Piece *p = path; p != next; p = p->next) writef(&name, "%s", p->text);
        Item item = {first, next, name.data, items.len};
        push(items, item);
        first = next->next;
    }
    if (imports)
        for (int start = 0; start < items.len;) {
            int stop = start + 1;
            while (stop < items.len && !apart(items.items[stop].head)) stop++;
            qsort(items.items + start, stop - start, sizeof(Item), by_path);
            for (int i = start; i < stop; i++) {
                Piece *head = items.items[i].head;
                head->blank = false;
                each (n, head->above) head->above.items[n].blank = false;
            }
            if (start) separate(items.items[start].head);
            start = stop;
        }
    Piece *last = open;
    each (i, items) {
        Item item = items.items[i];
        item.head->starts = true;
        item.comma->starts = item.comma->blank = false;
        link_pieces(last, item.head);
        last = item.comma;
    }
    link_pieces(last, close);
    close->starts = true;
    if (close->next->text) separate(close->next);
    return close->next;
}

// At one bracket depth, each segment contains a pipeline. The steps
// between pipes may themselves be chains of branches.
static void segment(Piece *first, Piece *end) {
    bool broken = false;
    Piece *start = first;
    for (Piece *p = first;; p = step(p)) {
        if (p == end || is(p, "|>")) {
            if (broken) {
                for (Piece *q = start; q != p; q = step(q))
                    if (is(q, "&")) q->starts = true;
                if (is(start->prev, "|>"))
                    start->prev->starts = true;
                else if (is(start->prev, "="))
                    start->starts = true;
            }
            if (p == end) break;
            broken = false;
            start = p->next;
        } else if (is(p, "&") && p->starts)
            broken = true;
    }
    for (Piece *p = first; p != end; p = step(p))
        if (is(p, "|>") && p->starts) {
            for (Piece *q = first; q != end; q = step(q))
                if (is(q, "|>")) q->starts = true;
            break;
        }
}

static void chains(Piece *start, Piece *end, bool block) {
    Piece *first = start;
    for (Piece *p = start; p != end; p = step(p)) {
        if (is(p, ",") || is(p, "=") || is(p, ";") || is(p, "?")) {
            segment(first, p);
            first = p->next;
        } else if (block && p != first && p->starts && separates(p->prev, p)) {
            segment(first, p);
            first = p;
        }
    }
    segment(first, end);
}

static bool broken(Piece *p) { return p->starts || p->above.len; }

static void list(Piece *open) {
    Piece *close = open->close;
    if (open->next == close) {
        if (!open->after && !close->above.len) close->starts = close->blank = false;
        return;
    }
    bool many = broken(close), guard = false;
    for (Piece *p = open->next; p != close; p = step(p)) {
        // A nested closing bracket belongs to the layout of the nested list.
        if (!closes(p) && broken(p)) many = true;
        if (is(p, "?")) guard = true;
    }
    if (many) {
        open->next->starts = close->starts = true;
        for (Piece *p = open->next; p != close; p = step(p))
            if (is(p, ",")) p->next->starts = true;
        if (!guard && !is(close->prev, ",")) comma(close->prev);
    } else if (is(close->prev, ","))
        remove_piece(close->prev);
}

static void reflow(Piece *begin, Piece *end, bool imports, bool exports) {
    statements(begin->next, end);
    for (Piece *p = begin->next; p != end; p = p->next)
        if (is(p, "{")) statements(p->next, p->close);
    Piece *first = begin->next;
    if (imports && is(first, "(")) first = header(first, true);
    if (exports && is(first, "(")) first = header(first, false);
    chains(begin->next, end, true);
    for (Piece *p = begin->next; p != end; p = p->next)
        if (opens(p)) chains(p->next, p->close, is(p, "{"));
    for (Piece *p = begin->next; p != end; p = p->next)
        if (opens(p) && !is(p, "{")) list(p);

    // A break anywhere in a block puts its body on a separate line.
    int breaks = 0;
    for (Piece *p = end->prev; p != begin; p = p->prev) {
        if (closes(p)) p->line = breaks;
        if (is(p, "{") && (p->after || breaks > p->close->line)) {
            p->next->starts = p->close->starts = true;
            breaks++;
        }
        if (broken(p)) breaks++;
    }
    // A multiline definition always stands apart from both neighbors.
    bool previous = false;
    for (Piece *start = first; start != end;) {
        bool many = false;
        int depth = 0;
        Piece *p = start;
        do {
            if (p != start && broken(p)) many = true;
            if (opens(p))
                depth++;
            else if (closes(p))
                depth--;
            p = p->next;
        } while (p != end && (depth || !p->starts || !separates(p->prev, p)));
        if (start != first && (many || previous)) separate(start);
        previous = many;
        start = p;
    }
}

static void new_line(Lines *lines, Line line) {
    line.closes = -1;
    push(*lines, line);
}

static void lines_of(Lines *lines, Piece *begin, Piece *end) {
    Piece *first = NULL;
    for (Piece *p = begin->next;; p = p->next) {
        if (p == end || broken(p) || p->prev->after) {
            if (first) new_line(lines, (Line) {.first = first, .last = p->prev, .comment = p->prev->after});
            first = NULL;
            each (i, p->above) {
                if (p->above.items[i].blank) new_line(lines, (Line) {0});
                new_line(lines, (Line) {.comment = p->above.items[i].text});
            }
            if (p->blank) new_line(lines, (Line) {0});
            if (p == end) break;
        }
        if (!first) first = p;
    }
}

// Attach comments and blank lines to the next token before moving anything.
// A divider and every line of a foreign region stand outside this layout.
static Lines layout(Tokens tokens, Module *m) {
    Lines lines = {0};
    Piece *pieces = alloc(sizeof(Piece) * tokens.len);
    bool first = true;
    int previous = 0;
    for (int i = 0; i < tokens.len;) {
        Piece *begin = alloc(sizeof(Piece)), *last = begin;
        Notes above = {0};
        for (;; i++) {
            Token t = tokens.items[i];
            bool blank = t.at.line > previous + 1;
            bool starts = t.at.line != previous;
            previous = t.at.line;
            if (t.kind == COMMENT) {
                if (starts)
                    push(above, ((Note) {t.text, blank}));
                else
                    last->after = t.text;
                continue;
            }
            Piece *p = &pieces[i];
            p->above = above;
            above = (Notes) {0};
            p->blank = blank;
            p->starts = starts;
            link_pieces(last, p);
            if (t.kind == RAW || t.kind == END) {
                if (last != begin) {
                    reflow(begin, p, first && m->imports.len, first && m->exports.len);
                    first = false;
                }
                lines_of(&lines, begin, p);
                if (t.kind == RAW) new_line(&lines, (Line) {.raw = t.text});
                i++;
                break;
            }
            p->text = t.text;
            p->kind = t.kind;
            if (t.close) p->close = &pieces[t.close];
            last = p;
        }
    }
    return lines;
}

typedef struct Level Level;

struct Level {
    Level *outer;
    Piece *open, *branch;
    int base, opened, statement, anchor;
    bool defines;
};

static bool definition(Line *line) {
    int depth = 0;
    for (Piece *p = line->first; p != line->last; p = p->next) {
        if (!depth && is(p, "=")) return true;
        if (opens(p)) depth++;
        if (closes(p)) depth--;
    }
    return false;
}

static bool branch(Piece *p) {
    if (!is(p, "(")) return false;
    Piece *next = p->close->next;
    return is(next, "{") || is(next, "->") || is(next, "<-");
}

static int maximum(int a, int b) { return a > b ? a : b; }

static void indent(Lines lines) {
    Level root = {0}, *top = &root;
    Piece *previous = NULL;
    each (i, lines) {
        Line *line = &lines.items[i];
        if (line->raw) previous = NULL;
        if (!line->first) continue;
        Piece *first = line->first, *end = line->last->next;
        for (Piece *p = first; p != end; p = p->next) p->line = i;
        // Leading closing brackets follow their innermost opener.
        Piece *rest = first;
        if (closes(first)) {
            line->indent = top->opened;
            line->closes = top->open->line;
            while (rest != end && closes(rest)) {
                top = top->outer;
                rest = rest->next;
            }
            top->anchor = line->indent;
            top->defines = false;
        } else if (!previous || opens(previous) || is(previous, ",") || is(previous, ";") ||
                   ((!top->open || is(top->open, "{")) && separates(previous, first))) {
            top->branch = NULL;
            line->indent = top->statement = top->anchor = top->base;
            top->defines = definition(line);
        } else if (is(first, "&") && top->branch) {
            line->align = top->branch;
            Line *head = &lines.items[line->align->line];
            if (line->align == head->first) head->moved = true;
            line->indent = top->anchor = head->indent;
            top->defines = false;
        } else if (is(first, "&") || is(first, "|>")) {
            line->indent = maximum(top->base, top->anchor + (top->defines && is(first, "|>")));
            top->anchor = line->indent;
            top->defines = false;
        } else if (!value(previous)) {
            line->indent = top->anchor = maximum(top->base, top->statement + 1);
            top->defines = definition(line);
        } else
            line->indent = maximum(top->base, top->anchor + 1);

        // All brackets opened on the same line indent once.
        Level *inside = top;
        int opened = is(first, "<-") || is(first, "->") ? top->anchor : line->indent;
        for (Piece *p = rest; p != end; p = p->next) {
            if (is(p, ",") || is(p, "=") || is(p, ";") || is(p, "?") || is(p, "|>"))
                top->branch = NULL;
            else if (!top->branch && branch(p))
                top->branch = p;
            if (opens(p)) {
                Level *inner = alloc(sizeof *inner);
                inner->outer = top;
                inner->open = p;
                inner->opened = opened;
                inner->base = opened + 1;
                inner->statement = inner->anchor = opened + (p == line->last);
                top = inner;
            } else if (closes(p)) {
                if (top->opened < opened) opened = top->opened;
                top = top->outer;
            }
        }
        line->named = top == inside && is(inside->open, "(") && first->kind != SYMBOL && first != line->last &&
                      first->next != line->last && (is(first->next, "=") || is(first->next, ":"));
        previous = line->last;
    }
}

static bool space(Piece *p, Piece *q, bool path) {
    if (is(p, "..")) return is(q, "=");
    if (is(p, "(") || is(p, "[") || is(p, ".") || is(p, "@") || is(p, "\x60") || is(p, "~")) return false;
    if (is(p, "{") && is(q, "}")) return false;
    if (is(q, ")") || is(q, "]") || is(q, ",") || is(q, ";") || is(q, ".")) return false;
    if ((is(q, "(") || is(q, "[")) && value(p)) return false;
    if (path && (is(p, "/") || is(q, "/"))) return false;
    return !is(p, "-") || value(p->prev);
}

static int width(Text text) {
    int n = 0;
    for (; *text; text++)
        if ((*text & 0xc0) != 0x80) n++;
    return n;
}

static void align_names(Lines lines) {
    for (int i = 0; i < lines.len;) {
        Line *line = &lines.items[i];
        if (!line->named) {
            i++;
            continue;
        }
        int stop = i, longest = 0;
        while (stop < lines.len) {
            Line *other = &lines.items[stop];
            if (!other->named || other->indent != line->indent ||
                !same(other->first->next->text, line->first->next->text))
                break;
            longest = maximum(longest, width(other->first->text));
            stop++;
        }
        for (; i < stop; i++) {
            Line *item = &lines.items[i];
            item->gap = longest - width(item->first->text);
        }
    }
}

static void join(Lines lines, bool imports) {
    bool header = imports;
    int depth = 0;
    each (i, lines) {
        Line *line = &lines.items[i];
        Piece *start = line->first;
        if (!start) continue;
        int column = 0;
        Buffer text = {0};
        for (Piece *p = start; p != line->last->next; p = p->next) {
            if (p != start && space(p->prev, p, header)) {
                int n = 1 + (p->prev == start ? line->gap : 0);
                writef(&text, "%*s", n, "");
                column += n;
            }
            p->column = column;
            column += width(p->text);
            writef(&text, "%s", p->text);
            if (opens(p)) depth++;
            if (closes(p) && !--depth) header = false;
        }
        line->text = text.data;
        if (line->closes >= 0)
            line->pad = lines.items[line->closes].pad;
        else if (line->align) {
            Piece *p = line->align;
            line->pad = maximum(0, lines.items[p->line].pad + p->column - 2);
        } else if (line->moved)
            line->pad = 2;
    }
}

// A comment on its own follows the indentation of the next statement.
// Consecutive comments after code line up in one column.
static void comments(Lines lines) {
    int indentation = 0, pad = 0;
    for (int i = lines.len - 1; i >= 0; i--) {
        Line *line = &lines.items[i];
        if (line->first) {
            indentation = line->indent + closes(line->first);
            pad = closes(line->first) ? 0 : line->pad;
        } else if (line->comment) {
            line->indent = indentation;
            line->pad = pad;
            line->text = line->comment;
        } else if (line->raw)
            indentation = pad = 0;
    }
    for (int i = 0; i < lines.len;) {
        Line *line = &lines.items[i];
        if (!line->comment || !line->first) {
            i++;
            continue;
        }
        int stop = i, column = 0;
        while (stop < lines.len) {
            Line *next = &lines.items[stop];
            if (!next->first || !next->comment || next->indent != line->indent) break;
            column = maximum(column, next->pad + width(next->text));
            stop++;
        }
        for (; i < stop; i++) {
            Line *next = &lines.items[i];
            next->text = fmt("%s%*s%s", next->text, 1 + column - next->pad - width(next->text), "", next->comment);
        }
    }
}

static Text render(Lines lines) {
    Buffer result = {0};
    bool blank = false, opened = false;
    each (i, lines) {
        Line *line = &lines.items[i];
        if (!line->text && !line->raw) {
            blank = true;
            continue;
        }
        if (result.len && blank && !opened && !closes(line->first)) writef(&result, "\n");
        blank = false;
        opened = opens(line->last);
        if (line->raw)
            writef(&result, "%s\n", line->raw);
        else {
            for (int n = 0; n < line->indent; n++) writef(&result, "\t");
            writef(&result, "%*s%s\n", line->pad, "", line->text);
        }
    }
    return result.data ? result.data : "";
}

// Parse both texts. Apart from import order and optional separators, their
// tokens, statement boundaries, comments and verbatim lines must agree.
typedef struct {
    Names code, imports, comments, foreign;
    Tokens written;
    Module module;
} Document;

static void sort(Names names) {
    if (names.len > 1) qsort(names.items, names.len, sizeof(Text), alphabetic);
}

static bool equal(Names a, Names b) {
    if (a.len != b.len) return false;
    each (i, a)
        if (!same(a.items[i], b.items[i])) return false;
    return true;
}

static Text last(Names names) { return names.len ? names.items[names.len - 1] : NULL; }

static Document read_document(Text file, Text source) {
    Document d = {.module = {.file = file, .path = ""}};
    Tokens tokens = scan(file, source);
    parse_tokens(&d.module, tokens);
    d.written = written(file, source);
    each (i, d.written) {
        Token t = d.written.items[i];
        if (t.kind == COMMENT) push(d.comments, t.text);
        if (t.kind == RAW) push(d.foreign, t.text);
    }
    sort(d.comments);
    each (i, d.module.imports) {
        Import im = d.module.imports.items[i];
        sort(im.names);
        Buffer names = {0};
        writef(&names, "%s=%s", im.alias, im.path);
        each (j, im.names) writef(&names, ",%s", im.names.items[j]);
        push(d.imports, names.data);
    }
    sort(d.imports);
    int start = d.imports.len ? tokens.items[0].close + 1 : 0;
    for (int i = start; i < tokens.len - 1; i++) {
        Text t = tokens.items[i].text;
        if (same(t, ";") && (!d.code.len || same(last(d.code), ";") || same(last(d.code), "{"))) continue;
        if (strchr(")]}", *t))
            while (same(last(d.code), ",") || same(last(d.code), ";")) --d.code.len;
        push(d.code, t);
    }
    while (same(last(d.code), ";")) --d.code.len;
    return d;
}

Text format_source(Text file, Text source) {
    Document before = read_document(file, source);
    Lines lines = layout(before.written, &before.module);
    indent(lines);
    align_names(lines);
    join(lines, before.imports.len != 0);
    comments(lines);
    Text result = render(lines);
    if (same(result, source)) return source;
    Document after = read_document(file, result);
    if (!equal(before.code, after.code) || !equal(before.imports, after.imports) ||
        !equal(before.comments, after.comments) || !equal(before.foreign, after.foreign))
        error((Place) {file, 1, 1}, "3.4", "Formatting would change the meaning of this file.");
    return result;
}
