// SPDX-License-Identifier: GPL-3.0-or-later
#include "editor.h"
#include <ctype.h>

typedef struct {
    Context context;
    Json *items;
    Names names;
} Offers;

static bool matches(Text word, Text prefix) {
    while (*word && *prefix) {
        if (tolower((unsigned char) *word) == tolower((unsigned char) *prefix)) ++prefix;
        word++;
    }
    return !*prefix;
}

static void offer(Offers *out, Text name, int kind, Node *target, Text path, Json *extra, int rank) {
    Context *c = &out->context;
    if (!*name || !matches(name, c->prefix) || index_of(out->names, name) >= 0) return;
    push(out->names, name);
    Json *item = object();
    put_text(item, "label", name);
    put_num(item, "kind", kind);
    put_text(item, "sortText", fmt("%d%s", rank, name));
    put(item, "textEdit", edit(c->word, name));
    if (path) {
        Json *details = object();
        put_text(details, "description", path);
        put(item, "labelDetails", details);
    }
    if (extra) {
        Json *edits = array();
        add(edits, extra);
        put(item, "additionalTextEdits", edits);
    }
    Text type = detail(target), comment = documentation(target);
    if (*type) put_text(item, "detail", type);
    if (*comment) put(item, "documentation", markdown("", comment));
    add(out->items, item);
}

static void value(Offers *out, Text name, Node *target, Text path, Json *extra, int rank) {
    bool type = *name == '#' || isupper((unsigned char) *name);
    if (*name != '#' && out->context.type != type) return;
    int kind = type ? 7 : 6;
    Node *t = type_of_name(target);
    if (t && (t->form == ARROW || t->form == BOTH)) kind = 3;
    if (target && target->value && target->value->form == FUNCTION) kind = 3;
    offer(out, name, kind, target, path, extra, rank);
}

static void exports(Offers *out, Module *module, bool automatic, bool all) {
    if (!module) return;
    read_exports(module);
    each (i, module->exports) {
        Text name = module->exports.items[i];
        Node *target = local_name(module, name);
        if (!all && *name == '#' && !out->context.type && index_of(module->open, name) < 0) continue;
        Json *change = automatic ? import_edit(out->context.file, module->path, NULL) : NULL;
        if (all)
            offer(out, name, 6, target, module->path, change, 1);
        else
            value(out, name, target, module->path, change, 1);
    }
}

// Complete an expression that ends in a dot by checking a temporary
// field access. Close only the brackets that enclose the cursor. The
// check records the type of the receiver even if that field is absent.
static Node *receiver(Context c) {
    File *f = c.file;
    Token last = token_at(f, c.before - 1);
    Use *use = use_at(f, last.at);
    if (use && use->expression && use->expression->inferred) return use->expression->inferred;
    if (use && use->target && use->kind != NAMESPACE) return type_of_name(use->target);
    if (last.kind == NAME && !same(token_at(f, c.before - 2).text, ".")) {
        Node *target = visible(f, c.cursor, last.text);
        if (target && type_of_name(target)) return type_of_name(target);
    }
    if (last.kind != NAME && !same(last.text, ")")) return NULL;
    Text line = f->source;
    for (int i = 1; i < c.cursor.line; i++) {
        Text next = strchr(line, '\n');
        if (!next) return NULL;
        line = next + 1;
    }
    Text start = advance(line, c.word.from.column - 1);
    Buffer b = {0};
    writef(&b, "%.*si_completion", (int) (start - f->source), f->source);
    for (int i = c.before; i >= 0; --i) {
        Token t = token_at(f, i);
        if (t.close > c.before) writef(&b, "%s", same(t.text, "(") ? ")" : same(t.text, "[") ? "]" : "}");
    }
    writef(&b, "\n");
    Source buffer = {f->path, b.data, uri_of(f->path), -1, documents};
    documents = &buffer;
    View view = {
        .root = f->view->root,
        .program = {.library = f->view->program.library, .expansion_seconds = f->view->program.expansion_seconds}};
    analyze(&view.program, view.root, true, false);
    documents = buffer.next;
    each (i, view.program.modules) {
        Module *m = view.program.modules.items[i];
        if (!same(m->file, f->path)) continue;
        File trial = {.view = &view, .module = m, .path = f->path, .source = b.data};
        Use *key = use_at(&trial, c.word.from);
        if (key && key->expression && key->expression->form == GET) return part(key->expression, 0)->inferred;
    }
    return NULL;
}

static void members(Offers *out, Node *t) {
    t = expand(t);
    if (!t) return;
    if (t->form == BOTH || t->form == EXCEPT) {
        members(out, part(t, 0));
        if (t->form == BOTH) members(out, part(t, 1));
        return;
    }
    if (t->form == CHOICE) {
        Offers left = {.context = out->context, .items = array()};
        members(&left, part(t, 0));
        each (i, left.names) {
            Text name = left.names.items[i];
            if (member_of(part(t, 1), name)) offer(out, name, 5, member_of(part(t, 0), name), NULL, NULL, 1);
        }
        return;
    }
    if (t->binding && t->binding->constructor) {
        Module *m = t->binding->module;
        if (m && !same(m->file, out->context.file->path) && index_of(m->open, t->binding->name) < 0) return;
    }
    Node *shape = structure(t);
    if (shape->form == KEYS)
        each (i, shape->parts) {
            Node *field = part(shape, i);
            if (field->label) offer(out, field->label, 5, field, NULL, NULL, 1);
        }
}

static void arguments(Offers *out, Node *fn) {
    fn = expand(fn);
    if (!fn) return;
    if (fn->form == BOTH || fn->form == CHOICE) {
        each (i, fn->parts) arguments(out, part(fn, i));
        return;
    }
    if (fn->form != ARROW) return;
    Node *input = part(fn, 0);
    Context c = out->context;
    int *dest = destinations(input, (Names) {0}, c.args);
    each (i, input->parts) {
        Node *item = part(input, i);
        Text name = item->label ? item->label : item->parameter;
        if (!name || item->rest != SINGLE) continue;
        bool present = false;
        for (int j = 0; j < c.argument; j++)
            if (dest[j] == i) present = true;
        if (!present) offer(out, fmt("%s = ", name), 5, item, NULL, NULL, 0);
    }
}

static bool header(Offers *out) {
    Context *c = &out->context;
    File *f = c->file;
    int n = 0;
    for (int pass = 0; pass < 2; pass++) {
        Token open = token_at(f, n);
        if (!same(open.text, "(") || !open.close) break;
        bool imports = false;
        for (int j = n + 1; j < open.close; j++)
            if (same(token_at(f, j).text, "/")) imports = true;
        if (c->before < open.close && c->before >= n) {
            if (imports) {
                Imports list = f->module->imports;
                each (i, list) {
                    Import *im = &list.items[i];
                    if (compare_places(c->cursor, im->origin.at) > 0 && compare_places(c->cursor, im->path_place) < 0) {
                        exports(out, im->module, false, true);
                        return true;
                    }
                }
                int k = c->before;
                while (k > n && (same(token_at(f, k).text, "/") || token_at(f, k).kind == NAME)) --k;
                if (k < c->before) c->word.from = token_at(f, k + 1).at;
                Modules modules = available(f);
                each (i, modules) offer(out, modules.items[i]->path, 9, NULL, NULL, NULL, 1);
            } else {
                Scope *s = &f->module->scope;
                each (j, s->bindings) {
                    Node *x = s->bindings.items[j];
                    if (index_of(f->module->exports, x->name) < 0) offer(out, x->name, 6, x, NULL, NULL, 1);
                }
            }
            return true;
        }
        if (!imports) break;
        n = open.close + 1;
        while (same(token_at(f, n).text, ";")) n++;
    }
    return false;
}

static void names(Offers *out) {
    Context c = out->context;
    File *f = c.file;
    if (same(token_at(f, c.before).text, "@") && same(token_at(f, c.before - 1).text, "="))
        offer(out, "extern", 3, NULL, NULL, NULL, 1);
    if (c.fn && !c.type) arguments(out, c.fn);
    each (i, f->uses) {
        Use *use = &f->uses.items[i];
        if (!use->declaration || !use->target || use->kind == NAMESPACE || use->kind == PROPERTY) continue;
        if (in_scope(f, c.cursor, use->target)) value(out, use->name, use->target, NULL, NULL, 1);
    }
    if (c.type) {
        static Text atoms[] = {"Any", "Array", "Bytes", "Data", "Float", "Handle", "Int", "Never", "String", NULL};
        for (int i = 0; atoms[i]; i++) offer(out, atoms[i], 7, NULL, NULL, NULL, 1);
    }
    Module *foundation = f->view->program.foundation;
    if (foundation)
        each (i, foundation->scope.bindings) {
            Node *x = foundation->scope.bindings.items[i];
            if (!same(x->name, "#Foreign") && !same(x->name, "#Compiler")) value(out, x->name, x, NULL, NULL, 1);
        }
    for (int pass = 0; pass < 2; pass++) {
        Module *m = pass ? f->view->program.prelude : f->module;
        if (!m || (pass && !strncmp(f->module->path, "std/", 4))) continue;
        each (i, m->imports) {
            Import *im = &m->imports.items[i];
            if (!c.type) offer(out, im->alias, 9, NULL, im->path, NULL, 2);
            each (j, im->names) {
                Text name = im->names.items[j];
                value(out, name, local_name(im->module, name), im->path, NULL, 2);
            }
        }
    }
    if (!*c.prefix) return;
    Modules all = available(f);
    each (i, all) {
        Module *m = all.items[i];
        Text alias = last_name(m->path);
        if (!c.type && matches(alias, c.prefix) && index_of(out->names, alias) < 0) {
            Json *extra = import_edit(f, m->path, NULL);
            if (extra) offer(out, alias, 9, NULL, m->path, extra, 3);
        }
        if (strlen(c.prefix) < 2 && !strncmp(m->path, "std/", 4)) continue;
        read_exports(m);
        each (j, m->exports) {
            Text name = m->exports.items[j];
            if (!matches(name, c.prefix) || index_of(out->names, name) >= 0) continue;
            if (*name == '#' && !c.type && index_of(m->open, name) < 0) continue;
            Json *extra = import_edit(f, m->path, name);
            if (extra) value(out, name, local_name(m, name), m->path, extra, 3);
        }
    }
}

Json *complete(Context c) {
    Json *out = object();
    Offers list = {.context = c, .items = array()};
    if (!c.prose && !header(&list)) {
        if (same(token_at(c.file, c.before).text, ".")) {
            Token last = token_at(c.file, c.before - 1);
            bool automatic = false;
            Node *target = visible(c.file, c.cursor, last.text);
            Module *m = last.kind == NAME && (!target || target->form == INPUT) &&
                                !same(token_at(c.file, c.before - 2).text, ".")
                            ? imported(c.file, last.text, &automatic)
                            : NULL;
            if (m)
                exports(&list, m, automatic, false);
            else
                members(&list, receiver(c));
        } else
            names(&list);
    }
    put_bool(out, "isIncomplete", !c.prose);
    put(out, "items", list.items);
    return out;
}
