// SPDX-License-Identifier: GPL-3.0-or-later
#include "editor.h"

int compare_places(Place a, Place b) {
    if (a.line != b.line) return a.line < b.line ? -1 : 1;
    return (a.column > b.column) - (a.column < b.column);
}

Node *local_name(Module *m, Text name) {
    if (m)
        for (Scope *s = &m->scope; s; s = s->outer)
            each (i, s->bindings)
                if (same(s->bindings.items[i]->name, name)) return s->bindings.items[i];
    return NULL;
}

Node *type_of_name(Node *target) {
    if (!target) return NULL;
    if (target->form == DEFINE) return part(target, 0);
    if (target->form != VAR && target->key_place && (target->label || target->parameter)) return target;
    return target->inferred ? target->inferred : target->annotation;
}

Text detail(Node *target) {
    Node *t = type_of_name(target);
    if (target && target->form == INPUT && target->module) return target->module->path;
    return t ? describe(t) : "";
}

Text documentation(Node *target) {
    if (!target || !target->module || !target->module->source) return "";
    Module *m = target->module;
    if (target->form == INPUT) return module_comment(m);
    Text comment = comment_above(m, at(target).line);
    if (!*comment && target->constructor && m->body) {
        Node *parent = union_of(m, target->name);
        if (parent) return comment_above(m, at(parent).line);
    }
    return comment;
}

Json *markdown(Text signature, Text comment) {
    Json *out = object();
    put_text(out, "kind", "markdown");
    Text code = *signature ? fmt("\x60\x60\x60i\n%s\n\x60\x60\x60", signature) : "";
    put_text(out, "value", *comment && *code ? fmt("%s\n\n%s", code, comment) : *code ? code : comment);
    return out;
}

static bool same_site(Place a, Place b) { return same(a.file, b.file) && !compare_places(a, b); }

Node *member_of(Node *type, Text name) {
    if (!type) return NULL;
    Node *t = expand(type);
    if (t->form == EXCEPT) return member_of(part(t, 0), name);
    if (t->form == BOTH || t->form == CHOICE) {
        Node *a = member_of(part(t, 0), name), *b = member_of(part(t, 1), name);
        if (a && b && a->key_place && b->key_place && !same_site(*a->key_place, *b->key_place)) return NULL;
        return a ? a : b;
    }
    if (t->binding && t->binding->constructor) t = part(t->binding, 0);
    return key(t, -1, name);
}

static void record(File *f, Place p, Text name, Node *target, Node *x, int kind, bool declaration) {
    if (!name || !*name || !same(p.file, f->path) || p.line < 1 || p.column < 1) return;
    Text start = advance(line_at(f, p.line), p.column - 1);
    if (*start == '@') {
        ++p.column;
        start++;
    }
    if (strncmp(start, name, strlen(name))) return;
    char after = start[strlen(name)];
    if (after && strchr("0123456789_abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ", after)) return;
    Use use = {span(p, units(name)), target, x, name, kind, declaration};
    push(f->uses, use);
}

static int kind_of(Node *target) {
    if (target->form == DEFINE || target->form == NAMED) return TYPE_NAME;
    if (target->owner && !target->value) return PARAMETER;
    Node *t = target->inferred ? target->inferred : target->annotation;
    if ((target->value && (target->value->form == FUNCTION || target->value->form == FOREIGN)) ||
        (t && (t->form == ARROW || t->form == BOTH)))
        return FUNCTION_NAME;
    return VARIABLE;
}

static Node *alias(File *file, Text name) {
    each (i, file->aliases)
        if (same(file->aliases.items[i]->name, name)) return file->aliases.items[i];
    return NULL;
}

static void imports(File *f, Module *m, bool implicit) {
    each (i, m->imports) {
        Import *im = &m->imports.items[i];
        if (!implicit)
            each (j, im->sites) {
                Token token = im->sites.items[j];
                Node *target = local_name(im->module, token.text);
                if (target) record(f, token.at, token.text, target, NULL, kind_of(target), false);
            }
        if (!im->alias || alias(f, im->alias)) continue;
        Node *target = node(INPUT, (Token) {.at = im->alias_place}, im->alias);
        target->module = im->module;
        push(f->aliases, target);
        if (!implicit) record(f, im->alias_place, im->alias, target, NULL, NAMESPACE, true);
    }
}

static void mention(File *f, Mention m) {
    Node *target = m.target;
    if (!target || !m.name || !m.site.file || !same(m.site.file, f->path)) return;
    Place p = m.site;
    Text name = m.name, dot = strchr(name, '.');
    Text line = line_at(f, p.line);
    if (*advance(line, p.column - 1) == '@') p.column++;
    if (!strncmp(line, "---", 3)) {
        int start = 3 + strspn(line + 3, " \t");
        if (!strncmp(line + start, name, strlen(name))) p.column = start + 1;
    }
    if (dot) {
        Text prefix = copy(name, dot - name);
        Node *a = alias(f, prefix);
        int length = units(prefix) + 1;
        if (!strncmp(advance(line, p.column - 1), prefix, strlen(prefix))) p.column += length;
        Place start = p;
        start.column -= length;
        if (a) record(f, start, prefix, a, NULL, NAMESPACE, false);
        name = dot + 1;
    }
    Text suffix = strchr(name, '~');
    if (suffix) name = copy(name, suffix - name);
    record(f, p, name, target, NULL, kind_of(target), m.declaration);
}

// An immediately applied generic disappears during parsing. Its
// parameters still have lexical scope in the original annotation.
static void applied(File *f, Node *type, Node *x) {
    if (!x || (x != type && x->parameters.len)) return;
    if (x->form == NAMED) {
        int i = index_of(type->parameters, x->name);
        if (i >= 0) record(f, at(x), x->name, type->variables[i], x, TYPE_NAME, false);
    }
    each (i, x->needs) applied(f, type, x->needs.items[i]);
    each (i, x->arguments) applied(f, type, x->arguments.items[i]);
    each (i, x->parts) applied(f, type, part(x, i));
}

static void walk(File *f, Node *x) {
    if (!x || x->form == QUOTE) return;
    if (x->form == FROZEN) {
        each (i, x->needs) walk(f, x->needs.items[i]);
        return;
    }
    if (x->variables && x->parameters.len && !x->variables[0]->module) {
        each (i, x->parameters) {
            Node *v = x->variables[i];
            v->owner = x;
            v->module = f->module;
            record(f, at(v), v->name, v, NULL, TYPE_NAME, true);
        }
        applied(f, x, x);
    }
    if (x->form == VAR && x->name && !x->binding && *x->name != '_' && !x->module) {
        // A syntax argument can introduce a name, or mention a name
        // that has no definition until the macro interprets it.
        Node *target = local_name(f->module, x->name);
        bool defined = target && target->generated && at(target).line == at(x).line;
        record(f, at(x), x->name, defined ? target : NULL, x, VARIABLE, defined);
    }
    if (x->form == FOREIGN) record(f, at(x), x->name, NULL, x, FUNCTION_NAME, false);
    if (x->form == VAR && x->name && x->name[0] == '_' && x->name[1]) record(f, at(x), x->name, x, x, PARAMETER, true);
    if (x->form == NAMED && !x->binding && x->name)
        record(f, at(x), same(x->token.text, "ByteSequence") ? x->token.text : x->name, NULL, x, TYPE_NAME, false);
    if (x->form == CALL) push(f->calls, x);
    if (x->form == GET && !x->binding && x->token.kind != INT && x->parts.len) {
        Node *target = member_of(part(x, 0)->inferred, x->name);
        record(f, at(x), x->name, target, x, PROPERTY, false);
    }
    if (x->form == KEYS) {
        Node *constructor = x->binding;
        each (i, x->parts) {
            Node *item = part(x, i);
            if (!item->key_place) continue;
            Text name = item->label ? item->label : item->parameter;
            Node *target = constructor ? member_of(part(constructor, 0), name) : item;
            record(f, *item->key_place, name, target, item, PROPERTY, !constructor);
        }
    }
    if (x->form == CALL) {
        Node *fn = part(x, 0), *args = part(x, 1);
        Node *type = expand(fn->inferred);
        Node *input = type && type->form == ARROW ? part(type, 0) : NULL;
        if (fn->binding && fn->binding->constructor) input = part(fn->binding, 0);
        if (input)
            each (i, args->parts) {
                Node *item = part(args, i);
                if (!item->label || !item->key_place) continue;
                Node *target = key(input, -1, item->label);
                if (!target && fn->binding && fn->binding->value && fn->binding->value->form == FUNCTION) {
                    Node *pattern = part(part(fn->binding->value, 0), 0);
                    each (j, pattern->parts) {
                        Node *p = part(pattern, j);
                        if (same(p->name, item->label) || same(p->label, item->label)) target = p;
                    }
                }
                if (target) record(f, *item->key_place, item->label, target, item, PROPERTY, false);
            }
    }
    walk(f, x->guard);
    walk(f, x->fallback);
    walk(f, x->annotation);
    each (i, x->needs) walk(f, x->needs.items[i]);
    each (i, x->arguments) walk(f, x->arguments.items[i]);
    each (i, x->parts) walk(f, part(x, i));
}

static int compare(const void *a, const void *b) {
    const Use *x = a, *y = b;
    int order = compare_places(x->where.from, y->where.from);
    if (order) return order;
    if (!x->target != !y->target) return x->target ? -1 : 1;
    // An argument label refers to its parameter even though a set item
    // in isolation can introduce a new label in the same place.
    if (x->kind == PROPERTY && y->kind == PROPERTY) return x->declaration - y->declaration;
    return y->declaration - x->declaration;
}

void index_file(File *f) {
    if (f->indexed) return;
    f->indexed = true;
    Module *m = f->module;
    imports(f, m, false);
    Module *prelude = f->view->program.prelude;
    if (prelude && prelude != m) imports(f, prelude, true);
    each (i, m->exported) {
        Token site = m->exported.items[i];
        Node *target = local_name(m, site.text);
        if (target) record(f, site.at, site.text, target, NULL, kind_of(target), false);
    }
    each (i, m->mentions) mention(f, m->mentions.items[i]);
    each (i, m->written) walk(f, m->written.items[i]);
    walk(f, m->body);
    if (f->uses.len > 1) qsort(f->uses.items, f->uses.len, sizeof(Use), compare);
    int count = 0;
    each (i, f->uses) {
        Use *use = &f->uses.items[i];
        if (count && !compare_places(f->uses.items[count - 1].where.from, use->where.from)) continue;
        f->uses.items[count++] = *use;
    }
    f->uses.len = count;
}

Use *use_at(File *file, Place p) {
    index_file(file);
    Use *end = NULL;
    each (i, file->uses) {
        Use *use = &file->uses.items[i];
        if (compare_places(use->where.from, p) > 0) break;
        int n = compare_places(p, use->where.to);
        if (n < 0) return use;
        if (!n) end = use;
    }
    return end;
}

Span definition(Use *use) {
    Node *target = use->target;
    if (!target) return use->where;
    Place p = use->kind == PROPERTY && target->key_place ? *target->key_place : at(target);
    if (!p.file) return use->where;
    return span(p, units(use->name));
}
