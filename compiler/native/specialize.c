// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// A branch can be checked against more than one input [4.9]. Its local
// bindings, inferred types and chosen operations belong to that check.
// Type definitions and references to enclosing bindings keep their identity.
typedef struct {
    Nodes original, copies;
} Copies;

static Node *duplicate(Copies *map, Node *x) {
    if (!x || x->form == DEFINE) return x;
    Node *copy = copy_node(x);
    push(map->original, x);
    push(map->copies, copy);
    copy->parts = (Nodes) {0};
    copy->needs = (Nodes) {0};
    copy->inferred = copy->expanded = NULL;
    copy->group = NULL;
    copy->target = NULL;
    copy->checking = copy->forward = false;
    each (i, x->parts) push(copy->parts, duplicate(map, part(x, i)));
    each (i, x->needs) push(copy->needs, duplicate(map, x->needs.items[i]));
    copy->guard = duplicate(map, x->guard);
    copy->fallback = duplicate(map, x->fallback);
    return copy;
}

static Node *redirect(Copies *map, Node *x) {
    if (!x || x->global) return x;
    each (i, map->original)
        if (map->original.items[i] == x) return map->copies.items[i];
    return x;
}

Node *copy_branch(Node *branch) {
    Copies map = {0};
    Node *result = duplicate(&map, branch);
    each (i, map.copies) {
        Node *x = map.copies.items[i];
        x->binding = redirect(&map, x->binding);
        x->value = redirect(&map, x->value);
        x->owner = redirect(&map, x->owner);
    }
    each (i, map.copies) {
        Node *x = map.copies.items[i];
        if (x->form == BLOCK) groups(x);
    }
    return result;
}
