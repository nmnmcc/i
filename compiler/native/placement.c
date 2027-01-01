// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// The type checker, patterns and calls use the same rule [4.16]. Destination
// indices refer to the written order of the parameters. A negative index
// means that the argument has no destination, even among the rest items.
int *destinations(Node *input, Names names, Node *args) {
    int positions = -1, labels = -1;
    each (i, input->parts) {
        Node *item = part(input, i);
        if (item->rest == POSITIONS) positions = i;
        if (item->rest == LABELS) labels = i;
    }
    int *result = alloc(args->parts.len * sizeof(int));
    bool *filled = alloc(input->parts.len * sizeof(bool));
    int next = 0;
    for (int pass = 0; pass < 2; pass++)
        each (i, args->parts) {
            Node *arg = part(args, i);
            if ((arg->label != NULL) != (pass == 0)) continue;
            int n = -1;
            if (arg->rest == OTHERS)
                next = input->parts.len;
            else if (arg->rest == LABELS)
                n = labels;
            else if (arg->rest == POSITIONS)
                n = positions;
            else if (arg->label) {
                each (k, input->parts)
                    if (same(arg->label, part(input, k)->label)) {
                        n = k;
                        break;
                    }
                if (n < 0 && labels < 0) {
                    int pos = 0;
                    each (k, input->parts) {
                        Node *item = part(input, k);
                        if (item->rest != SINGLE || item->label) continue;
                        Text name = pos < names.len ? names.items[pos] : item->parameter;
                        if (same(name, arg->label)) {
                            n = k;
                            break;
                        }
                        pos++;
                    }
                }
                if (n < 0) n = labels;
            } else {
                while (next < input->parts.len &&
                       (filled[next] || part(input, next)->label || part(input, next)->rest != SINGLE))
                    ++next;
                n = next < input->parts.len ? next++ : positions;
            }
            result[i] = n;
            if (n >= 0) filled[n] = true;
        }
    return result;
}

Nodes place(Node *input, Node *args, bool *ok) {
    Nodes placed = {0};
    *ok = true;
    int *dest = destinations(input, (Names) {0}, args);
    bool ignore = false, labels = false;
    each (i, input->parts) {
        Node *param = part(input, i);
        push(placed, NULL);
        if (param->rest == LABELS) labels = true;
        if (param->rest == OTHERS) ignore = true;
    }
    for (int pass = 0; pass < 2; pass++)
        each (i, args->parts) {
            Node *arg = part(args, i);
            if ((arg->label != NULL) != (pass == 0)) continue;
            if (arg->rest == OTHERS) {
                each (k, input->parts)
                    if (!placed.items[k]) placed.items[k] = named("?");
                ignore = true;
                continue;
            }
            if (arg->rest == LABELS)
                each (k, input->parts) {
                    Node *item = part(input, k);
                    if (item->label && !placed.items[k] && !fits(arg, item)) *ok = false;
                    if (!labels && item->parameter) *ok = false;
                }
            int n = dest[i];
            if (n < 0) {
                if (!ignore) *ok = false;
                continue;
            }
            placed.items[n] = unite(placed.items[n], field(arg, NULL, SINGLE));
        }
    each (i, input->parts) {
        Node *param = part(input, i);
        if (param->rest == SINGLE && !param->fallback && !placed.items[i]) *ok = false;
    }
    return placed;
}

// Express each branch in terms of the keys the caller supplied. An
// overlap with a single branch does not prove that every argument is
// accepted by the collection of branches [4.5, 4.16].
Node *accepted(Node *fn, Node *args) {
    fn = expand(fn);
    if (fn->parameters.len || args->form != KEYS) return NULL;
    if (fn->form == BOTH) {
        Node *a = accepted(part(fn, 0), args), *b = accepted(part(fn, 1), args);
        if (!a || !b) return NULL;
        return binary(CHOICE, fn->token, a, b);
    }
    if (fn->form != ARROW) return NULL;
    Node *input = part(fn, 0);
    each (i, args->parts)
        if (part(args, i)->rest) return NULL;
    int *dest = destinations(input, (Names) {0}, args);
    bool *filled = alloc(input->parts.len * sizeof(bool)), ignore = false;
    each (i, input->parts)
        if (part(input, i)->rest == OTHERS) ignore = true;
    Node *row = type_of(KEYS, NULL);
    each (i, args->parts) {
        int n = dest[i];
        Node *item = part(args, i);
        if (n < 0 && !ignore) return named("Never");
        if (n >= 0) filled[n] = true;
        push(row->parts, field(n >= 0 ? part(input, n) : named("Any"), item->label, SINGLE));
    }
    each (i, input->parts)
        if (!filled[i] && !part(input, i)->rest && !part(input, i)->fallback) return named("Never");
    return row;
}

// Field order in a value and in a compiled pattern.
KeyLayout key_layout(Node *keys) {
    KeyLayout l = {0};
    Node *more = NULL, *others = NULL;
    each (i, keys->parts) {
        Node *x = part(keys, i);
        if (x->rest == SINGLE && !x->label) push(l.fields, x);
        if (x->rest == POSITIONS) {
            l.rest |= 1;
            more = x;
        }
        if (x->rest == LABELS) {
            l.rest |= 2;
            others = x;
        }
        if (x->rest == OTHERS) l.rest |= 4;
    }
    l.positions = l.fields.len;
    each (i, keys->parts) {
        Node *x = part(keys, i);
        if (!x->label || x->rest != SINGLE) continue;
        push(l.fields, x);
        int k = l.fields.len - 1;
        while (k > l.positions && strcmp(x->label, l.fields.items[k - 1]->label) < 0) {
            l.fields.items[k] = l.fields.items[k - 1];
            k--;
        }
        l.fields.items[k] = x;
        l.labels++;
    }
    if (more) push(l.fields, more);
    if (others) push(l.fields, others);
    return l;
}

int field_offset(KeyLayout l, Node *x) {
    each (i, l.fields)
        if (l.fields.items[i] == x) return i;
    fatal("Missing field.");
}

bool same_keys(KeyLayout a, KeyLayout b) {
    if (a.rest || b.rest || a.positions != b.positions || a.labels != b.labels) return false;
    each (i, a.fields) {
        Node *x = a.fields.items[i], *y = b.fields.items[i];
        if (!same(x->label, y->label) || x->fallback || y->fallback) return false;
    }
    return true;
}

// What every value at this type reveals without inspecting the value.
Node *fixed_keys(Node *type) {
    Node *t = structure(type);
    if (!t) return NULL;
    if (t->form == EXCEPT) return fixed_keys(part(t, 0));
    if (t->form == BOTH || t->form == CHOICE) {
        Node *a = fixed_keys(part(t, 0)), *b = fixed_keys(part(t, 1));
        if (t->form == BOTH) return a ? a : b;
        return a && b && same_keys(key_layout(a), key_layout(b)) ? a : NULL;
    }
    if (t->form != KEYS) return NULL;
    each (i, t->parts)
        if (part(t, i)->rest != SINGLE || part(t, i)->fallback) return NULL;
    return t;
}
