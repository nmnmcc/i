// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// When a branch narrows one key of a set, its other keys keep their
// correlation with that one. For example, the first key of (0, Bool) -
// (0, #True) is still 0 and the second key is now #False.
static Node *other(Node *set, Node *item, int position) {
    Node *value = key(set, position, item->label);
    if (value) return value;
    each (i, set->parts) {
        Node *t = part(set, i);
        if (t->rest == OTHERS) return named("Any");
        if (t->rest == (item->label ? LABELS : POSITIONS)) return t;
    }
    return named("Never");
}

static Node *common_keys(Node *a, Node *b) {
    // When a label can be omitted, its absence may itself witness the
    // intersection. Keep that choice for the row solver.
    each (i, a->parts)
        if (part(a, i)->fallback) return binary(BOTH, (Token) {0}, a, b);
    each (i, b->parts)
        if (part(b, i)->fallback) return binary(BOTH, (Token) {0}, a, b);
    Node *set = type_of(KEYS, NULL);
    set->binding = a->binding;
    set->arguments = a->arguments;
    for (int labels = 0; labels < 2; labels++) {
        Node *x = a, *y = b;
        for (int pass = 0; pass < 2; pass++) {
            int pos = 0;
            each (i, x->parts) {
                Node *item = part(x, i);
                if (item->rest != SINGLE || !!item->label != labels) continue;
                Node *v = other(y, item, pos);
                bool included = pass && key(y, pos, item->label);
                if (!item->label) ++pos;
                if (included) continue;
                Node *t = intersect_type(item, v);
                if (atom(t, "Never")) return t;
                push(set->parts, field(t, item->label, SINGLE));
            }
            x = b;
            y = a;
        }
    }
    Node *pos = NULL, *labels = NULL;
    each (i, a->parts)
        each (j, b->parts) {
            Node *x = part(a, i), *y = part(b, j);
            if (!x->rest || !y->rest) continue;
            Node *v = x->rest == OTHERS   ? y->rest == OTHERS ? named("Any") : y
                      : y->rest == OTHERS ? x
                                          : intersect_type(x, y);
            if (atom(v, "Never")) continue;
            if (x->rest != LABELS && y->rest != LABELS) pos = v;
            if (x->rest != POSITIONS && y->rest != POSITIONS) labels = v;
        }
    if (atom(pos, "Any") && atom(labels, "Any"))
        push(set->parts, field(pos, NULL, OTHERS));
    else {
        if (pos) push(set->parts, field(pos, NULL, POSITIONS));
        if (labels) push(set->parts, field(labels, NULL, LABELS));
    }
    return set;
}

Node *intersect_type(Node *a, Node *b) {
    if (a == b || atom(b, "Any") || atom(a, "Never")) return a;
    if (atom(a, "Any") || atom(b, "Never")) return b;
    if (unknown(a) || unknown(b)) return binary(BOTH, (Token) {0}, a, b);
    if (!overlaps(a, b)) return named("Never");
    if (fits(a, b)) return a;
    if (fits(b, a)) return b;
    Node *x = expand(a), *y = expand(b);
    if (x->form == EXCEPT) return without_type(intersect_type(part(x, 0), b), part(x, 1));
    if (y->form == EXCEPT) return without_type(intersect_type(part(y, 0), a), part(y, 1));
    if (x->form == CHOICE) return unite(intersect_type(part(x, 0), b), intersect_type(part(x, 1), b));
    if (y->form == CHOICE) return unite(intersect_type(part(y, 0), a), intersect_type(part(y, 1), a));
    if (x->form == KEYS && y->form == KEYS) return common_keys(x, y);
    return binary(BOTH, (Token) {0}, a, b);
}

// For a fixed product, subtract a row by the first component that differs.
// A difference on the open part of a set stays a difference.
static Node *without_keys(Node *a, Node *b) {
    int n = 0;
    each (i, a->parts)
        if (part(a, i)->rest != SINGLE || part(a, i)->fallback) return NULL;
    each (i, b->parts)
        if (part(b, i)->fallback) return NULL;
    Node *row = copy_node(a);
    row->parts = (Nodes) {0};
    each (i, a->parts) push(row->parts, part(a, i));
    Node *result = named("Never");
    each (i, a->parts) {
        Node *one = part(a, i);
        Node *test = other(b, one, n);
        if (!one->label) ++n;
        Node *rest = without_type(one, test);
        if (!atom(rest, "Never")) {
            Node *piece = type_of(KEYS, NULL);
            piece->binding = a->binding;
            piece->arguments = a->arguments;
            each (k, a->parts) push(piece->parts, k == i ? field(rest, one->label, SINGLE) : part(row, k));
            result = unite(result, piece);
        }
        Node *same = intersect_type(one, test);
        if (atom(same, "Never")) break;
        part(row, i) = field(same, one->label, SINGLE);
    }
    return result;
}

Node *without_type(Node *t, Node *pattern) {
    if (!t || atom(t, "?") || atom(t, "Never") || atom(pattern, "Never")) return t;
    if (t == pattern || atom(pattern, "Any") || (unknown(t) && same(t->name, pattern->name))) return named("Never");
    if (unknown(t) || unknown(pattern)) return binary(EXCEPT, pattern->token, t, pattern);
    if (atom(t, "Bool") && pattern->binding && (atom(pattern, "#True") || atom(pattern, "#False"))) {
        Text opposite = atom(pattern, "#True") ? "#False" : "#True";
        Module *m = pattern->binding->module;
        Node *answer = named(opposite);
        each (i, m->scope.bindings)
            if (same(m->scope.bindings.items[i]->name, opposite)) answer->binding = m->scope.bindings.items[i];
        return answer;
    }
    Node *u = expand(t);
    if (u->form == CHOICE) {
        Node *a = without_type(part(u, 0), pattern), *b = without_type(part(u, 1), pattern);
        if (a == part(u, 0) && b == part(u, 1)) return t;
        return unite(a, b);
    }
    if (pattern->form == KEYS ? relation_of(t, pattern, false) : fits(t, pattern)) return named("Never");
    if (!overlaps(t, pattern)) return t;
    if (u->binding && u->binding == pattern->binding && u->arguments.len == 1 && pattern->arguments.len == 1) {
        Node *def = part(u->binding, 0);
        if (def->parts.len == 1 && def->parameters.len && atom(part(def, 0), def->parameters.items[0])) {
            Node *arg = without_type(u->arguments.items[0], pattern->arguments.items[0]);
            if (atom(arg, "Never")) return arg;
            Node *rest = copy_node(u);
            rest->arguments = (Nodes) {0};
            rest->expanded = NULL;
            push(rest->arguments, arg);
            return rest;
        }
    }
    if (u->form == EXCEPT && pattern->form == KEYS && expand(part(u, 0))->form == KEYS) {
        Node *basic = without_keys(expand(part(u, 0)), pattern);
        if (basic) return without_type(basic, part(u, 1));
    }
    if (pattern->form == KEYS && pattern->binding && u->form == NAMED && pattern->binding == u->binding) {
        Node *row = copy_node(structure(u));
        row->binding = u->binding;
        row->arguments = u->arguments;
        u = row;
    }
    if (u->form == KEYS && pattern->form == KEYS) {
        Node *rest = without_keys(u, pattern);
        if (rest) return rest;
    }
    return binary(EXCEPT, pattern->token, t, pattern);
}
