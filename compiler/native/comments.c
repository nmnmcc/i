// SPDX-License-Identifier: GPL-3.0-or-later
// The source of a comment is the module, including for definitions in regions.
#include "compiler.h"

Text source_line(Module *m, int line) {
    if (!m->lines.len) {
        for (Text p = m->source; *p;) {
            size_t n = strcspn(p, "\n");
            push(m->lines, copy(p, n - (n && p[n - 1] == '\r')));
            p += n + (p[n] == '\n');
        }
        push(m->lines, "");
    }
    return line > 0 && line <= m->lines.len ? m->lines.items[line - 1] : "";
}

static Text left(Text text) { return text + strspn(text, " \t"); }

static bool comment(Module *m, int line) { return !strncmp(left(source_line(m, line)), "//", 2); }

Text comment_above(Module *m, int line) {
    int first = line;
    while (first > 1 && comment(m, first - 1)) first--;
    Buffer result = {0};
    for (int i = first; i < line; i++) {
        Text text = left(source_line(m, i)) + 2;
        writef(&result, "%s%s", i == first ? "" : "\n", text + (*text == ' '));
    }
    return result.data ? result.data : "";
}

Text module_comment(Module *m) {
    int line = 1;
    source_line(m, 1);
    while (line <= m->lines.len) {
        while (line <= m->lines.len && !*left(source_line(m, line))) line++;
        if (!comment(m, line)) break;
        do line++;
        while (comment(m, line));
        if (*left(source_line(m, line))) break;
        Text text = comment_above(m, line);
        if (!strstr(text, "SPDX-License-Identifier")) return text;
    }
    return "";
}

static Node *binding(Node *pattern, Text name) {
    if (pattern->form == VAR && same(pattern->name, name)) return pattern;
    if (pattern->form == KEYS)
        each (i, pattern->parts) {
            Node *found = binding(part(pattern, i), name);
            if (found) return found;
        }
    return NULL;
}

Node *definition_of(Module *m, Text name) {
    each (i, m->body->parts) {
        Node *x = part(m->body, i);
        if (x->form == DEFINE && same(x->name, name)) return x;
        if (x->form == BIND) {
            Node *declared = binding(part(x, 0), name);
            if (declared) return declared;
        }
        if (x->form == MACRO && x->token.external < 0 && x->parts.len && part(x, 0)->parts.len &&
            same(part(part(x, 0), 0)->token.text, fmt("\"%s\"", name)))
            return x;
    }
    return NULL;
}

static bool contains(Node *type, Text name) {
    if (type->form == NAMED) return same(type->name, name);
    if (type->form == CHOICE)
        each (i, type->parts)
            if (contains(part(type, i), name)) return true;
    return false;
}

Node *union_of(Module *m, Text name) {
    each (i, m->body->parts) {
        Node *x = part(m->body, i);
        if (x->form == DEFINE && part(x, 0)->form == CHOICE && contains(part(x, 0), name) &&
            *comment_above(m, at(x).line))
            return x;
    }
    return NULL;
}
