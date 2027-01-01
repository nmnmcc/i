// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// Number the source statements before expansion or reachability analysis.
// This includes branches of macros and functions that are never called.
static Place start(Node *x) {
    Place result = at(x);
    if (x->form == OP || x->form == CALL || x->form == GET || x->form == PROVIDE) {
        Place first = start(part(x, 0));
        if (first.line < result.line || (first.line == result.line && first.column < result.column)) result = first;
        if (x->form == CALL && part(x, 1)->parts.len) {
            Place argument = at(part(part(x, 1), 0));
            if (argument.line < result.line) result = argument;
        }
    }
    return result;
}

static void survey(Program *p, Text file, Node *x, bool note) {
    if (!x || x->form == DEFINE || x->form == FOREIGN) return;
    if (x->form == BIND && (part(x, 1)->form == FUNCTION || part(x, 1)->form == FOREIGN)) note = false;
    if (note && x->form != BLOCK) {
        Place place = start(x);
        place.file = file;
        Point point = {place, false};
        push(p->points, point);
        x->point = p->points.len;
    }
    if (x->form == QUOTE) return;
    if (x->form == MACRO && same(x->name, "if") && part(x, 0)->parts.len == 3) {
        each (i, part(x, 0)->parts) survey(p, file, part(part(x, 0), i), i > 0);
        return;
    }
    each (i, x->parts) {
        bool branch = x->form == BRANCH || (x->form == OP && (same(x->name, "&&") || same(x->name, "||")));
        survey(p, file, part(x, i), x->form == BLOCK || (branch && i == 1));
    }
    survey(p, file, x->guard, false);
    survey(p, file, x->fallback, false);
}

void coverage_points(Program *p) {
    if (!p->project) return;
    each (i, p->order) {
        Module *m = p->order.items[i];
        Text suffix = strchr(m->path, '/');
        if (!suffix || ends(m->path, "_test") || !same(copy(m->path, suffix - m->path), p->project->name)) continue;
        survey(p, fmt("src%s.i", suffix), m->body, false);
    }
}
