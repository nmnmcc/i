// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// A type uses the same tree as a written type. Key metadata belongs to a use of a type,
// so putting it into a set makes a shallow copy.
Node *type_of(Form form, Text name) { return node(form, (Token) {.text = name}, name); }

Node *named(Text name) { return type_of(NAMED, name); }

Node *copy_node(Node *type) {
    Node *t = alloc(sizeof(Node));
    *t = *type;
    return t;
}

Node *field(Node *type, Text label, Rest rest) {
    Node *t = type ? copy_node(type) : named("?");
    t->label = label;
    t->rest = rest;
    t->parameter = NULL;
    t->fallback = NULL;
    return t;
}

bool atom(Node *t, Text name) { return t && t->form == NAMED && same(t->name, name); }

bool unknown(Node *t) {
    if (!t) return true;
    if (t->form != NAMED || t->binding) return false;
    static Text known[] = {"Int", "String", "Float", "Bool", "Array", "Bytes", "Handle", "Data", "Any", "Never", NULL};
    for (int i = 0; known[i]; i++)
        if (same(t->name, known[i])) return false;
    return true;
}

static Nodes replace(Nodes items, Substitution sub, bool needs) {
    Nodes result = {0};
    each (i, items) {
        Node *t = items.items[i];
        Node *item = substitute(t, sub);
        if (needs && t->rest == POSITIONS && item->form == KEYS) {
            each (k, item->parts) push(result, part(item, k));
        } else if (!(needs && t->rest == POSITIONS && atom(item, "Never")))
            push(result, item);
    }
    return result;
}

Node *substitute(Node *t, Substitution sub) {
    if (!t || !sub.parameters.len) return t;
    if (t->form == NAMED && !t->binding) {
        int i = index_of(sub.parameters, t->name);
        if (i >= 0 && i < sub.arguments.len && sub.arguments.items[i]) {
            Node *result = field(sub.arguments.items[i], t->label, t->rest);
            result->parameter = t->parameter;
            result->fallback = t->fallback;
            return result;
        }
    }
    if (!t->parts.len && !t->arguments.len && !t->needs.len) return t;
    Node *copy = copy_node(t);
    copy->parts = replace(t->parts, sub, t->row);
    copy->arguments = replace(t->arguments, sub, false);
    copy->needs = replace(t->needs, sub, true);
    copy->expanded = NULL;
    copy->predicate = 0;
    return copy;
}

static Node *definition(Node *type) {
    if (type->expanded) return type->expanded;
    Node *body = part(type->binding, 0);
    Names parameters = body->parameters;
    if (type->binding->parameters.len) {
        parameters = (Names) {0};
        each (i, body->parameters) push(parameters, body->parameters.items[i]);
        each (i, type->binding->parameters) push(parameters, type->binding->parameters.items[i]);
    }
    Node *t = substitute(body, (Substitution) {parameters, type->arguments});
    if (parameters.len && type->arguments.len) {
        t = copy_node(t);
        t->parameters = (Names) {0};
    }
    return type->expanded = t;
}

// Only parameters outside every set, array and function can carry an
// unguarded cycle through an alias. For example Id[T] = T exposes T,
// while List[T] = (..T) does not. Inspect each definition just once.
static void exposed(Node *def, Node *t) {
    if (!t || t->form == KEYS || t->form == ARROW || atom(t, "Array")) return;
    if (t->form == NAMED && t->binding) {
        Node *other = t->binding;
        if (other->constructor || other->invalid || other->form != DEFINE) return;
        if (other->checking) error(at(t), "4.2", "Unguarded cycle through '%s'.", other->name);
        check_alias(other);
        Names params = part(other, 0)->parameters;
        each (i, t->arguments)
            if (i < params.len && index_of(*other->exposed, params.items[i]) >= 0) exposed(def, t->arguments.items[i]);
        return;
    }
    if (t->form == NAMED && index_of(part(def, 0)->parameters, t->name) >= 0 && index_of(*def->exposed, t->name) < 0)
        push(*def->exposed, t->name);
    each (i, t->parts) exposed(def, part(t, i));
    each (i, t->arguments) exposed(def, t->arguments.items[i]);
}

void check_alias(Node *def) {
    if (def->checked) return;
    def->checking = true;
    def->exposed = alloc(sizeof(Names));
    exposed(def, part(def, 0));
    def->checking = false;
    def->checked = true;
}

Node *expand(Node *t) {
    while (t && t->form == NAMED && t->binding && !t->binding->constructor) {
        check_alias(t->binding);
        t = definition(t);
    }
    return t;
}

Node *structure(Node *t) {
    t = expand(t);
    if (t && t->form == NAMED && t->binding && t->binding->constructor) return definition(t);
    return t;
}

Node *key(Node *type, int position, Text label) {
    Node *t = structure(type);
    if (!t || t->form != KEYS) return NULL;
    each (i, t->parts) {
        Node *item = part(t, i);
        if (item->rest != SINGLE) continue;
        if (label ? same(item->label, label) : !item->label && position-- == 0) return item;
    }
    return NULL;
}

Node *base(Node *t) {
    if (!t || t->form != LITERAL) return t;
    return named(t->token.kind == INT ? "Int" : t->token.kind == FLOAT ? "Float" : "String");
}
