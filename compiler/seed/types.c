// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

static void show(Buffer *b, Node *t, int prec);

static void list(Buffer *b, Nodes items, Text open, Text close) {
    writef(b, "%s", open);
    each (i, items) {
        Node *t = items.items[i];
        if (i) writef(b, ", ");
        if (!t) {
            writef(b, "_");
            continue;
        }
        if (t->rest == OTHERS) {
            writef(b, "..");
            continue;
        }
        if (t->rest != SINGLE)
            writef(b, "%s", t->rest == LABELS ? ".. = " : "..");
        else if (t->label)
            writef(b, "%s = ", t->label);
        else if (t->parameter)
            writef(b, "%s : ", t->parameter);
        show(b, t, 0);
        if (t->fallback) writef(b, " = _");
    }
    writef(b, "%s", close);
}

static void show(Buffer *b, Node *t, int prec) {
    if (!t) {
        writef(b, "?");
        return;
    }
    if (t->form == NAMED && t->binding && !t->binding->constructor && t->token.text && strchr(t->token.text, '~'))
        t = expand(t);
    if (t->parameters.len) {
        writef(b, "[");
        each (i, t->parameters) writef(b, "%s%s", i ? ", " : "", t->parameters.items[i]);
        writef(b, "]");
    }
    switch (t->form) {
    case KEYS:
        list(b, t->parts, "(", ")");
        break;
    case ARROW:
        show(b, part(t, 0), 0);
        if (t->needs.len) list(b, t->needs, " <- (", ")");
        writef(b, " -> ");
        show(b, part(t, 1), 0);
        break;
    case CHOICE:
    case BOTH:
    case EXCEPT: {
        int n = t->form == CHOICE ? 1 : 2;
        if (prec > n) writef(b, "{ ");
        show(b, part(t, 0), n);
        writef(b, " %s ", t->form == CHOICE ? "|" : t->form == BOTH ? "&" : "-");
        show(b, part(t, 1), n + (t->form == EXCEPT));
        if (prec > n) writef(b, " }");
        break;
    }
    default:
        writef(b, "%s", t->name ? t->name : "?");
        if (t->arguments.len) list(b, t->arguments, "[", "]");
    }
}

Text describe(Node *t) {
    Buffer b = {0};
    show(&b, t, 0);
    return b.data;
}

void types(Program *p, FILE *out) {
    each (i, p->order) {
        Module *m = p->order.items[i];
        if (m == p->foundation || !strncmp(m->path, "std/", 4)) continue;
        each (k, m->scope.bindings) {
            Node *x = m->scope.bindings.items[k];
            if (x->form != VAR) continue;
            fprintf(out, "%s%s%s : %s\n", m->path, *m->path ? "." : "", x->name, describe(x->inferred));
        }
    }
}
