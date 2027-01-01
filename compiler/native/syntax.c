// SPDX-License-Identifier: GPL-3.0-or-later
#include "syntax.h"
#include <stdarg.h>

static Syntax *leaf(Text kind, Text text) {
    Syntax *s = alloc(sizeof(*s));
    s->kind = kind;
    s->text = text;
    return s;
}

static Syntax *tree(Text kind, ...) {
    Syntax *s = leaf(kind, "");
    va_list args;
    va_start(args, kind);
    Syntax *child;
    while ((child = va_arg(args, Syntax *))) push(s->children, child);
    va_end(args);
    return s;
}

#define make(kind, ...) tree(kind, __VA_ARGS__, (Syntax *) NULL)

static Syntax *string(Text text) { return leaf("String", text); }

static Syntax *boolean(bool value) { return leaf("Bool", value ? "True" : "False"); }

static Syntax *list(void) { return leaf("List", ""); }

static Syntax *option(Syntax *s) { return s ? make("Some", s) : leaf("None", ""); }

static Syntax *names(Names names) {
    Syntax *s = list();
    each (i, names) push(s->children, string(names.items[i]));
    return s;
}

static Syntax *literal(Node *x) {
    if (x->token.kind == INT) return leaf("Int", x->name);
    if (x->token.kind == FLOAT) return leaf("Float", x->name);
    Syntax *s = string("");
    s->literal = x->token;
    return s;
}

static Syntax *insert(Node *x) {
    Syntax *s = leaf("", "");
    s->insert = part(x, 0);
    return s;
}

static Node *bound(Writing w, Text name) {
    for (int i = w.names.len - 1; i >= 0; i--)
        if (same(w.names.items[i]->name, name)) return w.names.items[i];
    return NULL;
}

static Text spelling(Writing w, Node *x) {
    Text name = x->name;
    Node *local = bound(w, name);
    if (local) {
        if (w.module) {
            local->owner = w.owner;
            local->module = w.module;
            push(w.module->mentions, ((Mention) {at(x), local, name, x == local}));
        }
        return w.hygienic ? fmt("%s#?", name) : name;
    }
    Text qualified = w.qualify ? w.qualify(w.context, name, at(x)) : NULL;
    return qualified ? qualified : name;
}

static Text type_name(Writing w, Node *x) {
    Node *b = x->binding;
    if (b && b->module && !b->owner && *b->module->path && *b->module->path != '%')
        return fmt("%s~%s", b->name, b->module->path);
    return spelling(w, x);
}

static void bind(Writing *w, Node *x) {
    if (x->form == VAR || x->form == DEFINE) {
        if (x->name[0] != '_') push(w->names, x);
    } else if (x->form == KEYS)
        each (i, x->parts) bind(w, part(x, i));
}

static Syntax *type(Writing w, Node *x, bool generic);
static Syntax *pattern(Writing w, Node *x);
static Syntax *statement(Writing w, Node *x);
static Syntax *expression(Writing w, Node *x);

static Syntax *arguments(Writing w, Node *x) {
    Syntax *args = list();
    each (i, x->arguments) push(args->children, type(w, x->arguments.items[i], true));
    return args;
}

static Syntax *members(Writing w, Node *x, bool types) {
    Syntax *keys = list(), *positions = NULL, *labels = NULL;
    bool others = false, parameters = false;
    int n = 0;
    if (types)
        each (i, x->parts)
            if (part(x, i)->parameter || part(x, i)->fallback) parameters = true;
    each (i, x->parts) {
        Node *item = part(x, i);
        if (item->rest == OTHERS) {
            others = true;
            continue;
        }
        Syntax *value = types ? type(w, item, true) : pattern(w, item);
        if (item->rest == POSITIONS) {
            positions = value;
            continue;
        }
        if (item->rest == LABELS) {
            labels = value;
            continue;
        }
        Syntax *key = item->label ? leaf("KLab", item->label) : make("KPos", leaf("Int", fmt("%d", n++)));
        Syntax *name = item->parameter ? string(item->parameter) : NULL;
        Syntax *entry = parameters ? make("Tuple", key, option(name), boolean(item->fallback != NULL), value)
                                   : make("Tuple", key, value);
        push(keys->children, entry);
    }
    Syntax *rest = make("Others", boolean(others), option(positions), option(labels));
    return make(types ? (parameters ? "TParameters" : "TSet") : "PSet", keys, rest);
}

static void alternatives(Writing w, Syntax *items, Node *x) {
    if (x->form == CHOICE)
        each (i, x->parts) alternatives(w, items, part(x, i));
    else
        push(items->children, type(w, x, true));
}

static Syntax *type(Writing w, Node *x, bool generic) {
    if (!x) return leaf("THole", "");
    if (generic && x->parameters.len) return make("TGeneric", names(x->parameters), type(w, x, false));
    Syntax *s;
    switch (x->form) {
    case INSERT:
        return insert(x);
    case LITERAL:
        s = make("TLiteral", literal(x));
        break;
    case NAMED:
        s = make("TName", string(type_name(w, x)), arguments(w, x));
        break;
    case KEYS:
        s = members(w, x, true);
        break;
    case CHOICE: {
        Syntax *items = list();
        alternatives(w, items, x);
        s = make("TOr", items);
        break;
    }
    case BOTH:
    case EXCEPT:
        s = make(x->form == BOTH ? "TBoth" : "TWithout", type(w, part(x, 0), true), type(w, part(x, 1), true));
        break;
    case ARROW: {
        Syntax *needs = list(), *vars = list();
        each (i, x->needs) {
            Node *need = x->needs.items[i];
            if (need->rest)
                push(vars->children, string(need->name));
            else
                push(needs->children, type(w, need, true));
        }
        Syntax *a = make("Arrow", type(w, part(x, 0), true), needs, vars, type(w, part(x, 1), true));
        s = make("TFn", make("List", a));
        break;
    }
    default:
        error(at(x), "7.2", "Expected the syntax of a type.");
    }
    s->place = at(x);
    return s;
}

static Syntax *pattern(Writing w, Node *x) {
    Syntax *s;
    switch (x->form) {
    case INSERT:
        return insert(x);
    case VAR:
        if (x->annotation) {
            Syntax *name = same(x->name, "_") ? NULL : string(spelling(w, x));
            s = make("PAnn", option(name), type(w, x->annotation, true));
        } else
            s = same(x->name, "_") ? leaf("PWild", "") : leaf("PName", spelling(w, x));
        break;
    case LITERAL:
        s = make("PLit", literal(x));
        break;
    case KEYS:
        s = members(w, x, false);
        if (x->name) s = make("PCon", string(spelling(w, x)), s);
        break;
    default:
        error(at(x), "7.2", "Expected a pattern.");
    }
    if (x->fallback) s = make("PDefault", s, expression(w, x->fallback));
    s->place = at(x);
    return s;
}

static Syntax *items(Writing w, Node *x) {
    Syntax *s = list();
    each (i, x->parts) {
        Node *item = part(x, i);
        Syntax *value = expression(w, item);
        push(s->children,
             item->label ? make("Field", string(item->label), value) : make(item->rest ? "Spread" : "Elem", value));
    }
    return s;
}

static Syntax *branch(Writing w, Node *x) {
    Node *args = part(x, 0);
    bind(&w, args);
    Syntax *services = list();
    each (i, x->needs) {
        Node *need = x->needs.items[i];
        bind(&w, need);
        push(services->children, make("Tuple", string(spelling(w, need)), type(w, need->annotation, true)));
    }
    Syntax *guard = args->guard ? expression(w, args->guard) : NULL;
    Syntax *result = x->annotation ? type(w, x->annotation, true) : NULL;
    return make("Branch", pattern(w, args), option(guard), services, option(result), expression(w, part(x, 1)));
}

static Syntax *expression(Writing w, Node *x) {
    Syntax *s;
    switch (x->form) {
    case INSERT:
        return insert(x);
    case LITERAL:
        s = literal(x);
        break;
    case VAR:
        s = leaf("Var", spelling(w, x));
        break;
    case FOREIGN:
        s = leaf("External", x->name);
        break;
    case KEYS:
        s = make("Set", items(w, x));
        break;
    case CALL:
    case PROVIDE:
        s = make(x->form == CALL ? "Call" : "Give", expression(w, part(x, 0)), expression(w, part(x, 1)));
        break;
    case GET: {
        Node *receiver = part(x, 0);
        Text qualified = NULL;
        if (w.qualify && receiver->form == VAR && !bound(w, receiver->name))
            qualified = w.qualify(w.context, fmt("%s.%s", receiver->name, x->name), at(x));
        if (qualified)
            s = leaf("Var", qualified);
        else {
            Syntax *key = x->token.kind == INT ? make("KPos", leaf("Int", x->name)) : leaf("KLab", x->name);
            s = make("Get", expression(w, receiver), key);
        }
        break;
    }
    case OP:
        s = make("Call", leaf("Var", x->name), make("Set", items(w, x)));
        break;
    case MACRO:
        s = make("Macro", string(spelling(w, x)), arguments(w, x), items(w, part(x, 0)));
        break;
    case QUOTE:
        s = make("Quote", expression(w, part(x, 0)));
        break;
    case FUNCTION: {
        Syntax *branches = list();
        each (i, x->parts) push(branches->children, branch(w, part(x, i)));
        s = make("Fn", names(x->parameters), branches);
        break;
    }
    case BLOCK: {
        Syntax *stmts = list();
        int last = x->parts.len - 1;
        for (int i = 0; i < last; i++) {
            Node *stmt = part(x, i);
            if (stmt->form == BIND)
                bind(&w, part(stmt, 0));
            else if (stmt->form == DEFINE)
                bind(&w, stmt);
        }
        for (int i = 0; i < last; i++) push(stmts->children, statement(w, part(x, i)));
        s = make("Block", stmts, expression(w, part(x, last)));
        break;
    }
    default:
        error(at(x), "7.2", "Expected an expression in a template.");
    }
    if (x->form != MACRO && x->arguments.len) s = make("Instantiate", s, arguments(w, x));
    s->place = at(x);
    return s;
}

static Syntax *statement(Writing w, Node *x) {
    Syntax *s;
    if (x->form == BIND)
        s = make("Let", pattern(w, part(x, 0)), expression(w, part(x, 1)));
    else if (x->form == DEFINE) {
        Node *body = part(x, 0);
        s = make("TypeDef", string(spelling(w, x)), names(body->parameters), type(w, body, false));
    } else
        s = make("Do", expression(w, x));
    s->place = at(x);
    return s;
}

Syntax *syntax_expression(Writing writing, Node *x) { return expression(writing, x); }

Syntax *syntax_statements(Node *block) {
    Syntax *s = list();
    each (i, block->parts) push(s->children, statement((Writing) {0}, part(block, i)));
    return s;
}

static void references(Module *m, Node *x, Nodes *seen, Syntax *definitions) {
    if (!x) return;
    Node *b = x->binding;
    if (b && b->form == DEFINE && !b->owner &&
        (!b->constructor || b->module == m || b->module->path[0] == '%' || index_of(b->module->open, b->name) >= 0)) {
        bool known = false;
        each (i, *seen)
            if (seen->items[i] == b) known = true;
        if (!known) {
            push(*seen, b);
            Node *body = part(b, 0);
            Syntax *def = make("TypeDef", string(type_name((Writing) {0}, x)), names(body->parameters),
                               type((Writing) {0}, body, false));
            push(definitions->children, def);
            references(m, body, seen, definitions);
        }
    }
    each (i, x->parts) references(m, part(x, i), seen, definitions);
    each (i, x->arguments) references(m, x->arguments.items[i], seen, definitions);
    each (i, x->needs) references(m, x->needs.items[i], seen, definitions);
}

Syntax *syntax_type(Module *m, Node *x) {
    Syntax *definitions = list();
    Nodes seen = {0};
    references(m, x, &seen, definitions);
    return make("Type", type((Writing) {0}, x, true), definitions);
}
