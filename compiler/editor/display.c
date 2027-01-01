// SPDX-License-Identifier: GPL-3.0-or-later
#include "editor.h"
#include <ctype.h>

Json *hover(Use *use) {
    if (!use) return NULL;
    Json *out = object();
    Node *target = use->target;
    if (use->expression && use->expression->form == FOREIGN) {
        Node *fn = use->expression;
        Text binding = fmt("%s : %s", fn->binding->name, detail(fn->binding));
        put(out, "contents", markdown(binding, fmt("Binds the C function `%s` at compile time.", fn->name)));
        put(out, "range", range(use->where));
        return out;
    }
    Text shown = detail(target);
    if (use->kind == PROPERTY && use->expression && use->expression->inferred)
        shown = describe(use->expression->inferred);
    Text signature = use->name;
    if (*shown) signature = fmt("%s %s %s", use->name, use->kind == TYPE_NAME ? "=" : ":", shown);
    if (use->kind == NAMESPACE && *shown) signature = shown;
    put(out, "contents", markdown(signature, documentation(target)));
    put(out, "range", range(use->where));
    return out;
}

Json *colors(File *file) {
    Json *result = object(), *data = array();
    int line = 1, column = 1;
    each (i, file->uses) {
        Use *use = &file->uses.items[i];
        Place p = use->where.from;
        add(data, cJSON_CreateNumber(p.line - line));
        add(data, cJSON_CreateNumber(p.column - (p.line == line ? column : 1)));
        add(data, cJSON_CreateNumber(use->where.to.column - p.column));
        add(data, cJSON_CreateNumber(use->kind));
        add(data, cJSON_CreateNumber(use->declaration));
        line = p.line;
        column = p.column;
    }
    put(result, "data", data);
    return result;
}

Json *hints(File *file, Json *range) {
    Json *result = array();
    int first = number(get(range, "start"), "line") + 1,
        last = range ? number(get(range, "end"), "line") + 1 : INT32_MAX;
    each (i, file->uses) {
        Use *use = &file->uses.items[i];
        Node *x = use->target;
        if (!use->declaration || (use->kind != PARAMETER && use->kind != VARIABLE) || !x || x->annotation ||
            !x->inferred || use->where.from.line < first || use->where.from.line > last)
            continue;
        Text type = detail(x);
        if (units(type) > 60) type = fmt("%s...", copy(type, advance(type, 57) - type));
        Json *hint = object();
        put(hint, "position", position(use->where.to));
        put_text(hint, "label", fmt(" : %s", type));
        put_num(hint, "kind", 1);
        add(result, hint);
    }
    return result;
}

static int symbol_kind(int kind) {
    return kind == TYPE_NAME ? 5 : kind == FUNCTION_NAME ? 12 : kind == PROPERTY ? 7 : 13;
}

static bool top_level(Use *use) {
    return use->declaration && use->target && !use->target->owner &&
           (use->kind == FUNCTION_NAME || use->kind == VARIABLE || use->kind == TYPE_NAME);
}

static Json *symbol(Text name, int kind, Span where) {
    Json *o = object();
    put_text(o, "name", name);
    put_num(o, "kind", symbol_kind(kind));
    put(o, "selectionRange", range(where));
    return o;
}

Json *outline(File *f) {
    Json *result = array();
    each (i, f->uses) {
        Use *use = &f->uses.items[i];
        if (!top_level(use)) continue;
        Json *item = symbol(use->name, use->kind, use->where);
        Span whole = use->where;
        int end = use->where.from.line;
        while (end < f->lines.len) {
            Text line = line_at(f, end + 1);
            if (*line && *line != ' ' && *line != '\t' && !strchr("})&", *line)) break;
            end++;
        }
        while (end > use->where.from.line && !*line_at(f, end)) --end;
        whole.to.line = end;
        whole.to.column = 1 + units(line_at(f, end));
        put(item, "range", range(whole));
        put_text(item, "detail", detail(use->target));
        if (use->kind == TYPE_NAME) {
            Json *children = array();
            Node *t = part(use->target, 0);
            if (t->form == KEYS)
                each (j, t->parts) {
                    Node *field = part(t, j);
                    if (!field->key_place || !field->label) continue;
                    Span key = span(*field->key_place, units(field->label));
                    Json *child = symbol(field->label, PROPERTY, key);
                    put(child, "range", range(key));
                    put_text(child, "detail", describe(field));
                    add(children, child);
                }
            if (children->child) put(item, "children", children);
        }
        add(result, item);
    }
    return result;
}

static bool matches(Text name, Text query) {
    while (*name && *query) {
        if (tolower((unsigned char) *name) == tolower((unsigned char) *query)) ++query;
        ++name;
    }
    return !*query;
}

Json *symbols(Workspace *w, Text query) {
    load_clients(w, NULL);
    Json *out = array();
    each (i, w->views) {
        View *v = w->views.items[i];
        each (j, v->files) {
            File *f = v->files.items[j];
            if (f->readonly || !same(project_of(f->path), v->root)) continue;
            index_file(f);
            each (k, f->uses) {
                Use *use = &f->uses.items[k];
                if (!top_level(use) || !matches(use->name, query)) continue;
                Json *item = object();
                put_text(item, "name", use->name);
                put_num(item, "kind", symbol_kind(use->kind));
                put_text(item, "containerName", f->module->path);
                put(item, "location", location(use->where));
                add(out, item);
            }
        }
    }
    return out;
}

Json *lenses(File *f) {
    Json *out = array();
    Text path = f->module->path;
    bool test = ends(path, "_test") || (!*path && ends(f->path, "_test.i"));
    if (!test && *path && !ends(path, "/main")) return out;
    each (i, f->uses) {
        Use *use = &f->uses.items[i];
        if (!top_level(use) || (test ? index_of(f->module->exports, use->name) < 0 : !same(use->name, "main")))
            continue;
        Json *lens = object(), *cmd = object(), *args = array();
        add(args, cJSON_CreateString(test ? "test" : "run"));
        add(args, cJSON_CreateString(f->view->root));
        if (test) {
            add(args, cJSON_CreateString("--filter"));
            add(args, cJSON_CreateString(fmt("%s/%s", *path ? path : "test", use->name)));
        }
        put_text(cmd, "command", "i.run");
        put_text(cmd, "title", test ? "Run test" : "Run");
        put(cmd, "arguments", args);
        put(lens, "range", range(use->where));
        put(lens, "command", cmd);
        add(out, lens);
    }
    return out;
}
