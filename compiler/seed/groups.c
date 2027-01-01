// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// Type definitions and functions form separate graphs in each block.
// A written signature cuts the corresponding inference dependency.
typedef struct Vertex {
    Node *binding;
    int index, low;
    bool pending;
    struct Vertex *previous;
} Vertex;

typedef struct {
    Vertex *all, *top;
    int count, serial;
} Graph;

static void enter(Graph *g, Vertex *v);

static void references(Graph *g, Vertex *v, Node *x) {
    if (!x) return;
    bool type = v->binding->form == DEFINE;
    if (x->form == (type ? NAMED : VAR) && x->binding) {
        for (int i = 0; i < g->count; i++) {
            Vertex *next = g->all + i;
            if (next->binding != x->binding) continue;
            if (!next->index) {
                enter(g, next);
                if (next->low < v->low) v->low = next->low;
            } else if (next->pending && next->index < v->low)
                v->low = next->index;
            if (next == v) v->binding->group = alloc(sizeof(Group));
            break;
        }
    }
    if (type) {
        each (i, x->arguments) references(g, v, x->arguments.items[i]);
        each (i, x->needs) references(g, v, x->needs.items[i]);
    }
    references(g, v, x->guard);
    references(g, v, x->fallback);
    each (i, x->parts) references(g, v, part(x, i));
}

// Tarjan's algorithm. A singleton needs repeated inference only if it
// mentions itself.
static void enter(Graph *g, Vertex *v) {
    v->index = v->low = ++g->serial;
    v->previous = g->top;
    v->pending = true;
    g->top = v;
    references(g, v, v->binding->form == DEFINE ? part(v->binding, 0) : v->binding->value);
    if (v->index != v->low) return;
    Group *group = v->binding->group;
    if (g->top != v) group = alloc(sizeof(Group));
    Vertex *member;
    do {
        member = g->top;
        g->top = member->previous;
        member->pending = false;
        member->binding->group = group;
        if (group) push(group->members, member->binding);
    } while (member != v);
}

void groups(Node *block) {
    Graph graph = {0};
    each (i, block->parts) {
        Node *s = part(block, i);
        if (s->form != BIND || part(s, 1)->form != FUNCTION) continue;
        Node *name = part(s, 0);
        if (name->form != VAR || name->annotation || name->name[0] == '_') continue;
        if (!graph.all) graph.all = alloc(block->parts.len * sizeof(Vertex));
        graph.all[graph.count++].binding = name;
    }
    for (int i = 0; i < graph.count; i++)
        if (!graph.all[i].index) enter(&graph, graph.all + i);
}

void type_groups(Node *block) {
    Graph graph = {0};
    each (i, block->parts) {
        Node *s = part(block, i);
        if (s->form != DEFINE || s->invalid) continue;
        if (!graph.all) graph.all = alloc(block->parts.len * sizeof(Vertex));
        graph.all[graph.count++].binding = s;
    }
    for (int i = 0; i < graph.count; i++)
        if (!graph.all[i].index) enter(&graph, graph.all + i);
}
