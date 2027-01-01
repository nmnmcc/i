// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// Section 4.3 asks one question. Is there a value in all the positive
// types and none of the negative types? A recursive question has no new
// witness: a value is finite and a smaller witness would do.
typedef struct Term {
    Node *type;
    struct Term *next;
} Term;

typedef struct Question {
    Term *inside, *outside;
    struct Question *next;
    int round;
    bool active, found;
} Question;

typedef struct {
    Question *questions;
    int round;
    bool changed, cycle;
} Solver;

static bool possible(Term *inside, Term *outside, Solver *s);

bool equal_type(Node *a, Node *b) {
    if (a == b) return true;
    if (!a || !b || a->form != b->form || a->binding != b->binding || a->arguments.len != b->arguments.len ||
        a->parts.len != b->parts.len || a->needs.len != b->needs.len || !same(a->name, b->name))
        return false;
    each (i, a->arguments)
        if (!equal_type(a->arguments.items[i], b->arguments.items[i])) return false;
    each (i, a->parts) {
        Node *x = part(a, i), *y = part(b, i);
        if (x->rest != y->rest || !same(x->label, y->label) || !same(x->parameter, y->parameter) ||
            !!x->fallback != !!y->fallback || !equal_type(x, y))
            return false;
    }
    each (i, a->needs)
        if (!equal_type(a->needs.items[i], b->needs.items[i])) return false;
    return true;
}

static bool includes(Term *list, Node *t) {
    for (; list; list = list->next)
        if (equal_type(list->type, t)) return true;
    return false;
}

static bool same_terms(Term *a, Term *b) {
    for (Term *i = a; i; i = i->next)
        if (!includes(b, i->type)) return false;
    for (Term *i = b; i; i = i->next)
        if (!includes(a, i->type)) return false;
    return true;
}

static Term *add(Term *ts, Node *n) {
    if (includes(ts, n)) return ts;
    Term *t = alloc(sizeof *t);
    *t = (Term) {n, ts};
    return t;
}

static bool product(Node *t) { return t->form == KEYS || (t->form == NAMED && t->binding && t->binding->constructor); }

static int length(Node *set) {
    int n = 0;
    each (i, set->parts)
        if (part(set, i)->rest == SINGLE && !part(set, i)->label) ++n;
    return n;
}

static Node *extra(Node *set, bool label) {
    if (atom(set, "Data")) return set;
    each (i, set->parts) {
        Node *t = part(set, i);
        if (t->rest == OTHERS) return named("Any");
        if (t->rest == (label ? LABELS : POSITIONS)) return t;
    }
    return named("Never");
}

typedef struct {
    Term *inside, *outside;
    bool optional;
} Column;

typedef struct {
    Node *type;
    bool optional;
} Item;

typedef struct Row {
    Item *items;
    struct Row *next;
} Row;

// Each negative row must have a first key at which the witness differs.
// At all earlier keys the row still matches. Keeping these cases disjoint
// avoids enumerating every subset of the keys of a large record.
static bool escapes(Column *fields, int count, Row *rows, Solver *q) {
    if (!rows) return true;
    if (!count) return false;
    Column *next = alloc(sizeof(Column) * count);
    memcpy(next, fields, sizeof(Column) * count);
    for (int i = 0; i < count; i++) {
        Column field = fields[i];
        Item item = rows->items[i];
        Term outside = {item.type, field.outside}, inside = {item.type, field.inside};
        bool missing = field.optional && !item.optional;
        if (missing || possible(field.inside, &outside, q)) {
            next[i] = (Column) {field.inside, &outside, missing};
            if (escapes(next, count, rows->next, q)) return true;
        }
        bool optional = field.optional && item.optional;
        if (!optional && !possible(&inside, field.outside, q)) return false;
        next[i] = (Column) {add(field.inside, item.type), field.outside, optional};
    }
    return false;
}

static bool row_at(Node *set, int n, Names labels, Item *items) {
    int own = length(set);
    if (n < own || (n > own && atom(extra(set, false), "Never"))) return false;
    for (int i = 0; i < n; i++) items[i] = (Item) {i < own ? key(set, i, NULL) : extra(set, false), false};
    each (i, labels) {
        Node *t = key(set, -1, labels.items[i]);
        items[n + i] = (Item) {t ? t : extra(set, true), !t || t->fallback};
    }
    return true;
}

static bool has_row(Term *sets, Term *others, int n, Names labels, Solver *q) {
    int count = n + labels.len;
    Column *fields = alloc(sizeof(Column) * count);
    Item *items = alloc(sizeof(Item) * count);
    for (int i = 0; i < count; i++) fields[i].optional = true;
    for (Term *it = sets; it; it = it->next) {
        if (!row_at(it->type, n, labels, items)) return false;
        for (int i = 0; i < count; i++) {
            fields[i].inside = add(fields[i].inside, items[i].type);
            fields[i].optional &= items[i].optional;
        }
    }
    for (int i = 0; i < count; i++)
        if (!fields[i].optional && !possible(fields[i].inside, NULL, q)) return false;
    Row *rows = NULL;
    for (Term *it = others; it; it = it->next) {
        Item *row = alloc(sizeof(Item) * count);
        if (!row_at(it->type, n, labels, row)) continue;
        Row *link = alloc(sizeof *link);
        *link = (Row) {row, rows};
        rows = link;
    }
    return escapes(fields, count, rows, q);
}

// A further key can escape every row that fails to allow all its values.
static bool allowing(Term *sets, Term **others, bool labels, Solver *q) {
    Term *types = NULL;
    for (Term *it = sets; it; it = it->next) {
        Node *t = extra(it->type, labels);
        if (atom(t, "Never")) return false;
        types = add(types, t);
    }
    if (!possible(types, NULL, q)) return false;
    Term *all = NULL;
    for (Term *it = *others; it; it = it->next) {
        Term outside = {extra(it->type, labels), NULL};
        if (!possible(types, &outside, q)) all = add(all, it->type);
    }
    *others = all;
    return true;
}

static Node *data_fields(Node *shape) {
    Node *type = type_of(KEYS, NULL);
    if (!shape) {
        push(type->parts, field(named("Data"), NULL, POSITIONS));
        push(type->parts, field(named("Data"), NULL, LABELS));
    } else
        each (i, shape->parts) push(type->parts, field(named("Data"), part(shape, i)->label, SINGLE));
    return type;
}

static bool sets_left(Node *first, Term *yes, Term *no, Solver *q) {
    Node *shape = first->binding ? structure(first) : NULL;
    Term *positive = NULL, *negative = NULL;
    Names labels = {0};
    int least = 0, most = 0;
    for (int pass = 0; pass < 2; pass++)
        for (Term *it = pass ? no : yes; it; it = it->next) {
            Node *t = it->type;
            if (atom(t, "Data"))
                t = data_fields(shape);
            else if (product(t) && t->binding == first->binding)
                t = structure(t);
            else if (pass || unknown(t) || atom(t, "Any"))
                continue;
            else
                return false;
            int n = length(t);
            if (n > most) most = n;
            if (!pass && n > least) least = n;
            if (!t->row)
                each (i, t->parts) {
                    Text name = part(t, i)->label;
                    if (name && index_of(labels, name) < 0) push(labels, name);
                }
            if (pass)
                negative = add(negative, t);
            else
                positive = add(positive, t);
        }
    allowing(positive, &negative, true, q);
    for (int n = least; n <= most; n++)
        if (has_row(positive, negative, n, labels, q)) return true;
    return allowing(positive, &negative, false, q) && has_row(positive, negative, most, labels, q);
}

static bool arrays_left(Term *yes, Term *no, Solver *q) {
    Term *elements = NULL;
    for (Term *it = yes; it; it = it->next) {
        Node *t = it->type;
        if (atom(t, "Data"))
            elements = add(elements, t);
        else if (atom(t, "Array"))
            elements = add(elements, t->arguments.items[0]);
        else if (!unknown(t) && !atom(t, "Any"))
            return false;
    }
    // The array can have a separate element for each type it must avoid.
    for (; no; no = no->next) {
        Node *t = no->type;
        if (atom(t, "Data") || atom(t, "Array")) {
            Term outside = {atom(t, "Data") ? t : t->arguments.items[0], NULL};
            if (!possible(elements, &outside, q)) return false;
        }
    }
    return true;
}

static bool atomic(Term *yes, Term *no, Solver *q) {
    Node *first = NULL;
    bool data = false;
    for (Term *it = no; it; it = it->next) {
        if (atom(it->type, "Any") || includes(yes, it->type)) return false;
    }
    for (Term *it = yes; it; it = it->next) {
        Node *t = it->type;
        if (atom(t, "Never")) return false;
        if (atom(t, "Data"))
            data = true;
        else if (!unknown(t) && !atom(t, "Any"))
            first = t;
    }
    if (!first) return true;
    if (product(first)) return sets_left(first, yes, no, q);
    if (atom(first, "Array")) return arrays_left(yes, no, q);
    if (first->form == ARROW) {
        if (data) return false;
        Node *functions = NULL;
        for (Term *it = yes; it; it = it->next) {
            Node *t = it->type;
            if (unknown(t) || atom(t, "Any")) continue;
            if (t->form != ARROW) return false;
            functions = functions ? binary(BOTH, (Token) {0}, functions, t) : t;
        }
        for (; no; no = no->next)
            if (no->type->form == ARROW && simple_relation(functions, no->type, false)) return false;
        return true;
    }
    for (Term *it = yes; it; it = it->next) {
        Node *t = it->type;
        if (unknown(t) || atom(t, "Any") || atom(t, "Data")) continue;
        if (!simple_relation(first, t, true)) return false;
        if (t->form == LITERAL) first = t;
    }
    if (data && atom(first, "Handle")) return false;
    for (; no; no = no->next)
        if (!unknown(no->type) && simple_relation(first, no->type, false)) return false;
    return true;
}

static bool choose(Term *inside, Term *outside, Term *yes, Term *no, Solver *q) {
    if (!inside && !outside) return atomic(yes, no, q);
    bool positive = inside != NULL;
    Term *head = positive ? inside : outside;
    Node *t = expand(head->type);
    if (positive)
        inside = head->next;
    else
        outside = head->next;
    if (t->form != CHOICE && t->form != BOTH && t->form != EXCEPT) {
        if (positive ? includes(no, t) : includes(yes, t)) return false;
        Term atom = {t, positive ? yes : no};
        return choose(inside, outside, positive ? &atom : yes, positive ? no : &atom, q);
    }
    bool right = positive != (t->form == EXCEPT);
    Term a = {part(t, 0), positive ? inside : outside}, b = {part(t, 1), right ? inside : outside};
    if (positive == (t->form == CHOICE)) {
        return choose(positive ? &a : inside, positive ? outside : &a, yes, no, q) ||
               choose(right ? &b : inside, right ? outside : &b, yes, no, q);
    }
    if (positive == right) a.next = &b;
    return choose(positive ? &a : right ? &b : inside, !positive ? &a : !right ? &b : outside, yes, no, q);
}

// A witness consists of a finite number of constructors. Start with no
// recursive witnesses and remember every one found. An answer obtained
// through a cycle can grow in the next round, but cannot shrink.
static Term *terms(Term *list) {
    Term *result = NULL, **end = &result;
    for (; list; list = list->next) {
        if (includes(result, list->type)) continue;
        *end = alloc(sizeof(Term));
        (*end)->type = list->type;
        end = &(*end)->next;
    }
    return result;
}

static bool possible(Term *inside, Term *outside, Solver *s) {
    for (Term *t = inside; t; t = t->next)
        if (atom(t->type, "Never") || includes(outside, t->type)) return false;
    Question *q = s->questions;
    while (q && !(same_terms(inside, q->inside) && same_terms(outside, q->outside))) q = q->next;
    if (!q) {
        q = alloc(sizeof(Question));
        q->inside = terms(inside);
        q->outside = terms(outside);
        q->next = s->questions;
        s->questions = q;
    } else if (q->found)
        return true;
    else if (q->round == s->round) {
        if (q->active) s->cycle = true;
        return false;
    }
    q->active = true;
    q->round = s->round;
    q->found = choose(q->inside, q->outside, NULL, NULL, s);
    if (q->found) s->changed = true;
    q->active = false;
    return q->found;
}

static bool witness(Term *inside, Term *outside) {
    Solver s = {0};
    do {
        s.round++;
        s.changed = s.cycle = false;
        if (possible(inside, outside, &s)) return true;
    } while (s.changed && s.cycle);
    return false;
}

bool empty_type(Node *a) {
    Term t = {a, NULL};
    return !witness(&t, NULL);
}

bool relation_of(Node *a, Node *b, bool overlap) {
    Term right = {b, NULL}, left = {a, overlap ? &right : NULL};
    bool possible = witness(&left, overlap ? NULL : &right);
    return overlap ? possible : !possible;
}
