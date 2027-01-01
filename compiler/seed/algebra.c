// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

static bool literal_equal(Node *a, Node *b) {
    if (a->token.kind != b->token.kind) return false;
    if (same(a->name, b->name)) return true;
    if (a->token.kind == FLOAT) return strtod(a->name, NULL) == strtod(b->name, NULL);
    if (a->token.kind != STRING) return false;
    Units x = unescape(a->token), y = unescape(b->token);
    return x.len == y.len && (!x.len || !memcmp(x.items, y.items, x.len * sizeof(uint16_t)));
}

// Comparisons of two named types recur at each use of an alias. Share
// proofs within one question. An answer that used an assumption on its
// path is only valid on that path.
typedef struct Answer {
    Node *a, *b;
    struct Answer *next;
    bool result;
} Answer;

typedef struct {
    Answer *answers;
    unsigned assumptions;
} Proof;

typedef struct Pair {
    Node *a, *b;
    struct Pair *next;
    Proof *proof;
} Pair;

static bool relation(Node *a, Node *b, Pair *seen, bool overlap);
static bool subset(Node *a, Node *b, Pair *seen);

static Node *rest_for(Node *t, bool label) {
    each (i, t->parts) {
        Node *item = part(t, i);
        if (item->rest == OTHERS) return named("Any");
        if (item->rest == (label ? LABELS : POSITIONS)) return item;
    }
    return NULL;
}

static bool sets(Node *a, Node *b, Pair *seen, bool overlap) {
    if (a->row || b->row) {
        if (overlap) return true;
        each (i, a->parts) {
            Node *need = expand(part(a, i));
            bool found = false;
            each (j, b->parts) {
                Node *have = expand(part(b, j));
                if (have->rest == POSITIONS && same(have->name, need->name)) found = true;
                if (have->binding && have->binding == need->binding && relation(have, need, seen, false)) found = true;
            }
            if (!found) return false;
        }
        return true;
    }
    int position = 0;
    each (i, a->parts) {
        Node *arg = part(a, i);
        if (arg->rest != SINGLE) {
            if (!overlap) {
                if (arg->rest == OTHERS && (!rest_for(b, false) || !rest_for(b, true))) return false;
                Node *rest = rest_for(b, arg->rest == LABELS);
                if (!rest || (arg->rest != OTHERS && !relation(arg, rest, seen, false))) return false;
            }
            continue;
        }
        Node *item = key(b, position, arg->label);
        if (!item) item = rest_for(b, arg->label != NULL);
        if (!item && !(overlap && arg->fallback)) return false;
        if (item && !relation(arg, item, seen, overlap)) return false;
        if (!arg->label) ++position;
    }
    position = 0;
    each (i, b->parts) {
        Node *item = part(b, i);
        if (item->rest != SINGLE) continue;
        Node *arg = key(a, position, item->label);
        if (!overlap && arg && arg->fallback && !item->fallback) return false;
        if (!arg) {
            Node *rest = rest_for(a, item->label != NULL);
            if (!item->fallback && (!overlap || !rest || !relation(rest, item, seen, true))) return false;
            // A label may come from the source's rest. Its type then has
            // to fit the specific label on the right, even if optional.
            if (!overlap && rest && !relation(rest, item, seen, false)) return false;
        }
        if (!item->label) ++position;
    }
    return true;
}

// A callback can cover a union with several branches. Split the requested
// domain at a union and require the same result for each part of the domain.
static bool covers(Node *branches, Node *wanted, Pair *seen) {
    Node *input = part(wanted, 0);
    each (i, input->parts) {
        Node *item = part(input, i), *domain = expand(item);
        if (domain->form != CHOICE || item->rest != SINGLE) continue;
        each (j, domain->parts) {
            Node *piece = type_of(KEYS, NULL);
            each (k, input->parts)
                push(piece->parts, k == i ? field(part(domain, j), item->label, SINGLE) : part(input, k));
            Node *arrow = binary(ARROW, wanted->token, piece, part(wanted, 1));
            arrow->needs = wanted->needs;
            if (!relation(branches, arrow, seen, false)) return false;
        }
        return true;
    }
    return false;
}

// A client that promises M can call a function needing N only when the
// service supplied by M fits the one requested by N (Section 4.6).
static bool requirements(Nodes needs, Nodes offers, Pair *seen) {
    each (i, needs) {
        Node *need = expand(needs.items[i]);
        if (atom(need, "#Fail") && need->arguments.len && empty_type(need->arguments.items[0])) continue;
        bool found = false;
        each (k, offers) {
            Node *have = expand(offers.items[k]);
            if (need->rest == POSITIONS || have->rest == POSITIONS) {
                if (need->rest == have->rest && same(need->name, have->name)) found = true;
            } else if (need->binding && need->binding == have->binding &&
                       subset(structure(have), structure(need), seen))
                found = true;
            if (found) break;
        }
        if (!found) return false;
    }
    return true;
}

static bool prove(Node *a, Node *b, Pair *pair, bool overlap);

static bool relation(Node *a, Node *b, Pair *seen, bool overlap) {
    if (a == b || !a || !b || atom(a, "?") || atom(b, "?")) return true;
    if (a->form == b->form && a->parts.len && a->parts.items == b->parts.items) return true;
    if (a->form == NAMED && b->form == NAMED && a->binding && a->binding == b->binding &&
        a->arguments.items == b->arguments.items)
        return true;
    if (atom(a, "Never")) return !overlap;
    if (atom(b, "Never")) return false;
    if (atom(b, "Any") || (overlap && atom(a, "Any"))) return true;
    if (a->form == NAMED && b->form == NAMED && a->binding && a->binding == b->binding && !a->arguments.len)
        return true;
    Proof local = {0}, *proof = seen ? seen->proof : &local;
    bool named_pair = a->form == NAMED && b->form == NAMED;
    for (Pair *p = seen; p; p = p->next) {
        if ((a == p->a && b == p->b) || (named_pair && equal_type(a, p->a) && equal_type(b, p->b))) {
            proof->assumptions++;
            return true;
        }
    }
    Pair pair = {a, b, seen, proof};
    if (overlap || !named_pair || !(a->binding || b->binding)) return prove(a, b, &pair, overlap);
    for (Answer *known = proof->answers; known; known = known->next)
        if (equal_type(a, known->a) && equal_type(b, known->b)) return known->result;
    unsigned before = proof->assumptions;
    bool result = prove(a, b, &pair, false);
    if (proof->assumptions == before) {
        Answer *answer = alloc(sizeof *answer);
        *answer = (Answer) {a, b, proof->answers, result};
        proof->answers = answer;
    }
    return result;
}

static bool prove(Node *a, Node *b, Pair *pair, bool overlap) {
    if (atom(a, "Bool") && (atom(b, "#True") || atom(b, "#False"))) return overlap;
    if (atom(b, "Bool") && (atom(a, "#True") || atom(a, "#False"))) return true;
    if (atom(a, "Bool") && atom(b, "Bool")) return true;
    a = expand(a);
    b = expand(b);
    if (atom(a, "?") || atom(b, "?")) return true;
    // Negating a partial structural proof is unsound. Leave differences
    // on the right to the finite-witness decision procedure.
    if (b->form == EXCEPT) return false;
    if (a->form == CHOICE) {
        bool first = relation(part(a, 0), b, pair, overlap);
        if (first == overlap) return first;
        return relation(part(a, 1), b, pair, overlap);
    }
    if (b->form == CHOICE) return relation(a, part(b, 0), pair, overlap) || relation(a, part(b, 1), pair, overlap);
    if (b->form == BOTH) return relation(a, part(b, 0), pair, overlap) && relation(a, part(b, 1), pair, overlap);
    if (a->form == BOTH) {
        bool left = relation(part(a, 0), b, pair, overlap);
        if (overlap) return left && relation(part(a, 1), b, pair, true);
        return left || relation(part(a, 1), b, pair, false) || (b->form == ARROW && covers(a, b, pair));
    }
    if (a->form == EXCEPT) return !overlap && relation(part(a, 0), b, pair, false);
    // A type parameter can overlap another type. An inclusion, however,
    // has to hold for every choice of its argument [4.3].
    if (unknown(a) || unknown(b))
        return overlap || atom(a, "Never") || atom(b, "Any") || (unknown(a) && unknown(b) && same(a->name, b->name));
    if (atom(b, "Data") || (overlap && atom(a, "Data"))) {
        Node *other = atom(b, "Data") ? a : b;
        if (other->form == ARROW || atom(other, "Handle") || (!overlap && atom(other, "Any"))) return false;
        if (atom(other, "Array")) return overlap || relation(other->arguments.items[0], named("Data"), pair, false);
        if (other->binding && other->binding->constructor) other = structure(other);
        if (other->form == KEYS)
            each (i, other->parts) {
                Node *item = part(other, i);
                if (overlap && (item->rest != SINGLE || item->fallback)) continue;
                if (item->rest == OTHERS || !relation(item, named("Data"), pair, overlap)) return false;
            }
        return true;
    }
    if (a->form == LITERAL && b->form == LITERAL) return literal_equal(a, b);
    if (a->form == LITERAL) a = base(a);
    if (b->form == LITERAL) {
        if (!overlap) return false;
        b = base(b);
    }
    if (a->binding && a->binding == b->binding && (a->form == KEYS || b->form == KEYS))
        return sets(structure(a), structure(b), pair, overlap);
    if (a->form != b->form) return false;
    if (a->form == NAMED) {
        if (a->binding != b->binding || (!a->binding && !same(a->name, b->name))) return false;
        if (overlap && (atom(a, "Array") || atom(a, "Handle"))) return true;
        // C storage can both produce and consume a value. A handle is invariant.
        if (atom(a, "Handle") && !relation(b->arguments.items[0], a->arguments.items[0], pair, false)) return false;
        if (a->arguments.len != b->arguments.len) return false;
        each (i, a->arguments)
            if (!relation(a->arguments.items[i], b->arguments.items[i], pair, overlap)) return false;
        return true;
    }
    if (a->form == KEYS) return a->binding == b->binding && sets(a, b, pair, overlap);
    if (a->form == ARROW) {
        if (overlap) return true;
        if (a->parameters.len) {
            a = instantiate(a, part(b, 0));
            if (!a) return false;
        }
        Node *input = part(b, 0);
        each (i, input->parts) {
            Node *item = part(input, i);
            if (!item->parameter) continue;
            Node *actual = key(part(a, 0), i, NULL);
            if (!actual || !same(actual->parameter, item->parameter)) return false;
        }
        return subset(input, part(a, 0), pair) && subset(part(a, 1), part(b, 1), pair) &&
               requirements(a->needs, b->needs, pair);
    }
    return true;
}

bool simple_relation(Node *a, Node *b, bool overlap) { return relation(a, b, NULL, overlap); }

// Structural comparison proves most inclusions. With unions on either
// side of a product a single branch need not cover the entire product.
// The same issue occurs in the input and output of an arrow.
static bool subset(Node *a, Node *b, Pair *seen) {
    if (relation(a, b, seen, false)) return true;
    Node *left = expand(a), *right = expand(b);
    if (left->row || right->row) return false;
    if (atom(left, "Array") || left->form == KEYS || left->form == CHOICE || left->form == BOTH ||
        left->form == EXCEPT || (left->binding && left->binding->constructor) || right->form == CHOICE ||
        right->form == BOTH || right->form == EXCEPT)
        return relation_of(a, b, false);
    return false;
}

bool fits(Node *a, Node *b) { return subset(a, b, NULL); }

bool overlaps(Node *a, Node *b) {
    if (!a || !b || atom(a, "?") || atom(b, "?")) return true;
    if (atom(a, "Never") || atom(b, "Never")) return false;
    if (atom(a, "Bool") && (atom(b, "#True") || atom(b, "#False"))) return true;
    if (atom(b, "Bool") && (atom(a, "#True") || atom(a, "#False"))) return true;
    return relation_of(a, b, true);
}

Node *unite(Node *a, Node *b) {
    if (!a || atom(a, "Never")) return b;
    if (!b || atom(b, "Never")) return a;
    if (a == b) return a;
    if (atom(a, "?") || atom(b, "?")) return atom(a, "?") ? a : b;
    if (atom(a, "Any") || atom(b, "Any")) return atom(a, "Any") ? a : b;
    if (a->form == EXCEPT && fits(part(a, 1), b) && fits(b, part(a, 0))) return part(a, 0);
    if (b->form == EXCEPT && fits(part(b, 1), a) && fits(a, part(b, 0))) return part(b, 0);
    if (unknown(a) || unknown(b)) {
        if (a->form == b->form && same(a->name, b->name)) return a;
        return binary(CHOICE, (Token) {.text = "|"}, a, b);
    }
    if ((atom(a, "#True") && atom(b, "#False")) || (atom(a, "#False") && atom(b, "#True"))) {
        Node *type = named("Bool");
        type->binding = lookup(&a->binding->module->scope, "Bool");
        return type;
    }
    if ((a->form != EXCEPT || !unknown(part(a, 0))) && (b->form != EXCEPT || !unknown(part(b, 0)))) {
        if (fits(a, b)) return b;
        if (fits(b, a)) return a;
    }
    return binary(CHOICE, (Token) {.text = "|"}, a, b);
}
