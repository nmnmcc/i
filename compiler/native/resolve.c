// SPDX-License-Identifier: GPL-3.0-or-later
#include "syntax.h"

Names position_names(Node *patterns) {
    Names names = {0};
    int count = patterns->form == FUNCTION ? patterns->parts.len : 1;
    for (int n = 0; n < count; n++) {
        Node *keys = patterns->form == FUNCTION ? part(part(patterns, n), 0) : patterns;
        int index = 0;
        each (i, keys->parts) {
            Node *item = part(keys, i);
            if (item->rest == LABELS) return (Names) {0};
            if (item->rest != SINGLE || item->label) continue;
            if (names.len == index) push(names, NULL);
            Text *known = &names.items[index++];
            Text name = item->form == VAR ? item->name : item->parameter;
            if (!name) continue;
            if (*name == '_') name++;
            if (*name) *known = !*known || same(*known, name) ? name : "-";
        }
    }
    each (i, names) {
        Text name = names.items[i];
        if (!name) continue;
        for (int k = i + 1; k < names.len; k++)
            if (same(name, names.items[k])) {
                names.items[i] = NULL;
                names.items[k] = NULL;
            }
        if (same(name, "-")) names.items[i] = NULL;
    }
    return names;
}

static Node *local(Scope *scope, Text name) {
    each (i, scope->bindings)
        if (same(scope->bindings.items[i]->name, name)) return scope->bindings.items[i];
    return NULL;
}

static void resolve_module(Program *p, Module *m);

static void declare_loaded(Program *p);

static Module *from_import(Program *p, Import *im) {
    if (im->module) return im->module;
    Module *m = prelude_module(p, im);
    declare_loaded(p);
    return m;
}

static Node *implicit(Program *p, Text name) {
    each (i, p->prelude->imports) {
        Import *im = &p->prelude->imports.items[i];
        if (index_of(im->names, name) < 0) continue;
        Module *m = from_import(p, im);
        resolve_module(p, m);
        Node *target = lookup(&m->scope, name);
        if (!target || index_of(m->exports, name) < 0)
            error(im->origin.at, "3.14", "No export '%s' in %s.", name, im->path);
        return target;
    }
    return NULL;
}

Node *lookup(Scope *scope, Text name) {
    for (; scope; scope = scope->outer) {
        Node *n = local(scope, name);
        if (!n && scope->implicit) {
            n = implicit(scope->implicit, name);
            if (n) push(scope->bindings, n);
        }
        if (n) return n;
    }
    return NULL;
}

typedef struct {
    Node *macro;
    Scope *scope;
    Node *statement;
} Pending;

typedef VECTOR(Pending) Calls;

typedef struct {
    Program *p;
    Module *m;
    bool implicit;
    Calls *calls;
    Node *statement;
} Resolver;

// Expansions resolve in the scope that held the invocation. Keep scopes in the
// compiler arena with the tree, including blocks outside functions.
static Scope *nested(Scope *outer, Node *fn) {
    Scope *child = alloc(sizeof(Scope));
    child->outer = outer;
    child->fn = fn;
    return child;
}

static void use(Module *from, Scope *into) {
    each (i, from->imports) {
        Import *im = &from->imports.items[i];
        each (j, im->names) {
            Text name = im->names.items[j];
            Node *target = lookup(&im->module->scope, name);
            Token location = im->sites.items[j];
            if (!target || index_of(im->module->exports, name) < 0) {
                if (!im->module->damaged || index_of(im->module->exports, name) < 0)
                    note(location.at, "3.14", "No export '%s' in %s.", name, im->path);
                target = node(VAR, location, name);
                target->invalid = true;
                target->module = im->module;
            }
            if (local(into, name)) note(location.at, "3.14", "Repeated import of '%s'.", name);
            push(into->bindings, target);
        }
    }
}

static Module *imported(Resolver r, Text alias) {
    for (int n = 0; n <= (int) r.implicit; n++) {
        Module *m = n ? r.p->prelude : r.m;
        each (i, m->imports)
            if (same(m->imports.items[i].alias, alias)) {
                m->imports.items[i].used = true;
                Module *target = from_import(r.p, &m->imports.items[i]);
                resolve_module(r.p, target);
                return target;
            }
    }
    return NULL;
}

// Remember uses before expansion. Even a name that a macro discards counts.
static void mention(Resolver r, Node *target, Text name, bool construct, Place site) {
    target->used = true;
    if (documents) push(r.m->mentions, ((Mention) {site, target, name, false}));
    if (target->statement && r.statement) push(r.statement->references, target);
    if (target->module == r.m) {
        if (target->statement && !r.statement) target->mentioned = true;
    } else if (same(name, target->name))
        each (i, r.m->imports) {
            Import *im = &r.m->imports.items[i];
            if (index_of(im->names, name) < 0) continue;
            if (index_of(im->mentions, name) < 0) push(im->mentions, name);
            if (construct && index_of(im->module->open, name) < 0)
                error(site, "3.14", "The constructor of '%s' is private.", name);
        }
}

static Node *find(Resolver r, Scope *scope, Node *x, Text name, bool construct) {
    Text dot = strchr(name, '.');
    Node *target = NULL;
    Text suffix = strchr(name, '~');
    if (suffix) {
        Text key = copy(name, suffix - name);
        each (i, r.p->modules) {
            Module *m = r.p->modules.items[i];
            if (same(m->path, suffix + 1)) target = local(&m->scope, key);
        }
    } else if (!dot)
        target = lookup(scope, name);
    else {
        Text alias = copy(name, dot - name);
        Module *m = imported(r, alias);
        if (!m) error(at(x), "3.10", "'%s' is not an imported module.", alias);
        {
            Text key = dot + 1;
            if (m->damaged && !local(&m->scope, key)) longjmp(*recovery, 1);
            if (index_of(m->exports, key) < 0) missing_export(x, alias, m, key);
            target = lookup(&m->scope, key);
            if (construct && index_of(m->open, key) < 0)
                error(at(x), "3.14", "The module '%s' exports the type '%s'. Its constructor is private.", alias, key);
        }
    }
    if (target && target->invalid) longjmp(*recovery, 1);
    if (!target && x->form == MACRO) error(at(x), "7.1", "Undefined macro '%s'.", name);
    if (construct && target && target->module == r.p->foundation && r.m != r.p->foundation && r.m != r.p->host &&
        (same(target->name, "#Compiler") || same(target->name, "#Foreign")))
        error(at(x), same(target->name, "#Compiler") ? "3.10" : "5.1", "Only the host can make %s.", target->name);
    if (!target) error(at(x), "3.10", "The name '%s' is not defined.", name);
    if (construct && !target->constructor) error(at(x), "3.10", "'%s' is not a constructor.", name);
    if (construct && target->module && target->module != r.m && target->module != r.p->foundation &&
        index_of(target->module->open, target->name) < 0)
        error(at(x), "3.14", "The constructor of '%s' is private.", name);
    mention(r, target, name, construct, at(x));
    return target;
}

static bool parameter(Scope *scope, Text name) {
    for (; scope; scope = scope->outer)
        if (index_of(scope->parameters, name) >= 0) return true;
    return false;
}

// A list of services and a set type can have the same spelling. The
// occurrence of the parameter in a function's needs disambiguates them.
bool need_parameter(Node *t, Text name) {
    each (i, t->needs) {
        Node *need = t->needs.items[i];
        if (need->rest == POSITIONS && atom(need, name)) return true;
    }
    each (i, t->parts)
        if (need_parameter(part(t, i), name)) return true;
    each (i, t->arguments) {
        Node *arg = t->arguments.items[i];
        if (!arg) continue;
        if (arg->form == KEYS)
            each (k, arg->parts)
                if (part(arg, k)->rest == POSITIONS && atom(part(arg, k), name)) return true;
        if (need_parameter(arg, name)) return true;
    }
    return false;
}

// Keep type parameters out of the value scope. The editor still needs
// a distinct definition for each binder, including shadowed parameters.
static void bind_types(Resolver r, Scope *scope, Node *x) {
    scope->parameters = x->parameters;
    scope->variables = x->variables;
    if (scope->variables)
        each (i, scope->parameters) {
            Node *name = scope->variables[i];
            name->module = r.m;
            name->owner = x;
            push(r.m->mentions, ((Mention) {at(name), name, name->name, true}));
        }
}

static void resolve_type(Resolver r, Scope *outer, Node *t) {
    if (!t) return;
    if (t->form == INSERT) error(at(t), "7.2", "An insertion requires a template.");
    Scope scope = {.outer = outer};
    bind_types(r, &scope, t);
    if (t->form == NAMED) {
        if (same(t->name, "Bytes")) {
            Node *bytes = lookup(&scope, "Bytes");
            if (bytes) mention(r, bytes, t->name, false, at(t));
        }
        if (same(t->name, "ByteSequence")) t->name = "Bytes";
        static Text atoms[] = {"Any",   "Data",  "Never",        "Int",    "Float", "String",
                               "Array", "Bytes", "ByteSequence", "Handle", NULL};
        bool known = parameter(&scope, t->name);
        if (known && documents)
            for (Scope *s = &scope; s; s = s->outer) {
                int pos = index_of(s->parameters, t->name);
                if (pos < 0) continue;
                if (s->variables) push(r.m->mentions, ((Mention) {at(t), s->variables[pos], t->name, false}));
                break;
            }
        for (int i = 0; atoms[i]; i++)
            if (same(atoms[i], t->name)) known = true;
        if (!known) {
            t->binding = find(r, &scope, t, t->name, false);
            if (strchr(t->name, '~')) t->name = t->binding->name;
        }
        if ((same(t->name, "Array") || same(t->name, "Handle")) && t->arguments.len != 1)
            error(at(t), "4.2", "%s takes one type argument.", t->name);
        if (t->binding && t->binding->form == DEFINE) {
            Node *body = part(t->binding, 0);
            each (k, t->arguments) {
                Node *arg = t->arguments.items[k];
                if (arg && arg->form == KEYS && k < body->parameters.len &&
                    need_parameter(body, body->parameters.items[k]))
                    arg->row = true;
            }
            if (body->parameters.len != t->arguments.len && !(body->form == ARROW && !t->arguments.len))
                error(at(t), "4.2", "Wrong number of type arguments for '%s'.", t->name);
            each (i, t->binding->parameters) {
                Text name = t->binding->parameters.items[i];
                push(t->arguments, named(name));
            }
        }
    }
    each (i, t->arguments) {
        if (!t->arguments.items[i]) error(at(t), "3.5", "A type must specify its arguments.");
        resolve_type(r, &scope, t->arguments.items[i]);
    }
    each (i, t->parts) resolve_type(r, &scope, part(t, i));
    each (i, t->needs) resolve_type(r, &scope, t->needs.items[i]);
}

static void declare(Resolver r, Scope *scope, Node *x, Node *value) {
    if (x->form == VAR || x->form == DEFINE) {
        if (x->name[0] == '_') return;
        if (local(scope, x->name)) error(at(x), "3.10", "Repeated definition of '%s'.", x->name);
        push(scope->bindings, x);
        if (documents) push(r.m->mentions, ((Mention) {at(x), x, x->name, true}));
        x->owner = scope->fn;
        x->module = r.m;
        if (scope == &r.m->scope) {
            x->statement = r.statement;
            r.statement->binds = true;
        }
        x->value = value;
        // The enclosing function, not the constructor call, supplies the
        // parameters closed over by a local type [4.2].
        if (x->form == DEFINE && x->owner)
            for (Scope *s = scope; s; s = s->outer) {
                each (i, s->parameters) {
                    Text name = s->parameters.items[i];
                    if (index_of(part(x, 0)->parameters, name) < 0 && index_of(x->parameters, name) < 0)
                        push(x->parameters, name);
                }
            }
        if (x->form == DEFINE && x->name[0] == '#') {
            if (part(x, 0)->form != KEYS) error(at(x), "4.2", "A nominal type requires a set.");
            x->constructor = ++r.p->constructors;
        }
        if ((scope == &r.m->scope && x->form == VAR) || x->constructor) {
            push(r.p->globals, x);
            x->global = r.p->globals.len;
        }
    } else if (x->form == KEYS)
        each (i, x->parts) declare(r, scope, part(x, i), NULL);
}

static void expression(Resolver r, Scope *scope, Node *x);
static void block(Resolver r, Scope *scope, Node *b);

static void pattern(Resolver r, Scope *scope, Node *x) {
    if (x->form == INSERT) error(at(x), "7.2", "An insertion requires a template.");
    if (x->form == KEYS) {
        if (x->name) x->binding = find(r, scope, x, x->name, true);
        Names names = {0};
        each (i, x->parts) {
            Node *item = part(x, i);
            if (item->form == VAR && !same(item->name, "_")) {
                Text n = item->name + (item->name[0] == '_');
                if (index_of(names, n) >= 0) error(at(item), "3.10", "Repeated binding '%s'.", n);
                push(names, n);
            }
            pattern(r, scope, item);
        }
        if (x->guard) expression(r, scope, x->guard);
    }
    resolve_type(r, scope, x->annotation);
    if (x->fallback) expression(r, scope, x->fallback);
}

typedef struct {
    Resolver resolver;
    Scope *scope;
} NamesInScope;

static Text qualify(void *context, Text name, Place site) {
    NamesInScope *c = context;
    Resolver r = c->resolver;
    Text dot = strchr(name, '.');
    Node *b = NULL;
    if (dot) {
        Module *m = imported(r, copy(name, dot - name));
        if (m && index_of(m->exports, dot + 1) >= 0) b = lookup(&m->scope, dot + 1);
    } else
        b = lookup(c->scope, name);
    if (b) mention(r, b, name, false, site);
    if (!b || b->owner || !b->module || !*b->module->path || *b->module->path == '%') return NULL;
    return fmt("%s~%s", b->name, b->module->path);
}

static Node *quotation(Resolver r, Scope *scope, Node *x, bool hygienic) {
    if (documents) push(r.m->written, x);
    NamesInScope at_call = {r, scope};
    Writing w = {
        .hygienic = hygienic, .qualify = qualify, .context = &at_call, .module = documents ? r.m : NULL, .owner = x};
    Syntax *syntax = syntax_expression(w, x);
    return quote_syntax(r.p, x->token, syntax);
}

static bool takes_syntax(Node *item) {
    if (!item) return false;
    if (item->form == VAR) item = item->annotation;
    return item && (item->form == NAMED || item->form == KEYS) && same(item->name, "#Syntax");
}

static void static_type(Scope *scope, Node *type) {
    if (!type) return;
    if (type->form == NAMED && (parameter(scope, type->name) || (type->binding && type->binding->owner)))
        error(at(type), "7.1", "The type '%s' is not known at compile time.", type->name);
    each (i, type->arguments) static_type(scope, type->arguments.items[i]);
    each (i, type->parts) static_type(scope, part(type, i));
    each (i, type->needs) static_type(scope, type->needs.items[i]);
}

static void earlier(Node *call, Node *target) {
    if (call->definitions && target->module && same(at(target).file, at(call).file) && target->value &&
        (at(target).line > at(call).line || (at(target).line == at(call).line && at(target).column >= at(call).column)))
        error(at(call), "7.1", "'%s' is defined after the compile-time call.", target->name);
}

static void macro_arguments(Resolver r, Scope *scope, Node *x) {
    Node *target = x->binding, *fn = target->value, *args = part(x, 0);
    if (!target->global || !fn || (fn->form != FUNCTION && fn->form != FOREIGN))
        error(at(x), "7.1", "A compile-time call requires a top-level function.");
    earlier(x, target);
    if (documents) {
        each (i, x->arguments) push(r.m->written, x->arguments.items[i]);
        push(r.m->written, args);
    }
    Node *type = target->annotation;
    Node *params = type && type->form == ARROW ? part(type, 0) : fn->form == FUNCTION ? part(part(fn, 0), 0) : NULL;
    if (x->arguments.len && !fn->parameters.len && !(type && type->parameters.len)) {
        if (!params || !params->parts.len || !takes_syntax(part(params, 0)))
            error(at(x), "7.1", "'%s' does not take type syntax.", target->name);
        Nodes all = {0};
        each (i, x->arguments) {
            Node *t = x->arguments.items[i];
            if (!t) error(at(x), "7.1", "Expected the syntax of a type.");
            push(all, quote_syntax(r.p, t->token, syntax_type(r.m, t)));
        }
        each (i, args->parts) push(all, part(args, i));
        args->parts = all;
        x->arguments = (Nodes) {0};
    } else
        each (i, x->arguments) static_type(scope, x->arguments.items[i]);
    int position = 0;
    each (i, args->parts) {
        Node *arg = part(args, i);
        if (arg->rest) error(at(arg), "7.1", "A compile-time argument cannot be spread.");
        int n = 0;
        Node *param = NULL;
        if (params)
            each (j, params->parts) {
                Node *item = part(params, j);
                Text name = item->label         ? item->label
                            : item->parameter   ? item->parameter
                            : item->form == VAR ? item->name
                                                : NULL;
                if (name && *name == '_') name++;
                if (arg->label ? (same(arg->label, name) || item->rest == LABELS)
                               : (!item->label && (item->rest == POSITIONS || n++ == position))) {
                    param = item;
                    break;
                }
            }
        if (!arg->label) position++;
        if (arg->form != FROZEN && takes_syntax(param)) {
            Node *value = quotation(r, scope, arg, false);
            value->label = arg->label;
            value->key_place = arg->key_place;
            part(args, i) = value;
        }
    }
    expression(r, scope, args);
}

static void expression(Resolver r, Scope *scope, Node *x) {
    if (x->form == MACRO && same(x->name, "extern"))
        error(at(x), "6.1", "Use @extern as the value of a typed top-level definition.");
    each (i, x->arguments) resolve_type(r, scope, x->arguments.items[i]);
    switch (x->form) {
    case VAR:
        x->binding = find(r, scope, x, x->name, x->token.kind == TYPE);
        break;
    case GET: {
        Node *receiver = part(x, 0);
        if (receiver->form == VAR && (!lookup(scope, receiver->name) || x->token.kind == TYPE) &&
            imported(r, receiver->name))
            x->binding = find(r, scope, x, fmt("%s.%s", receiver->name, x->name), x->token.kind == TYPE);
        else
            expression(r, scope, receiver);
        break;
    }
    case FUNCTION: {
        Scope *fn = nested(scope, x);
        bind_types(r, fn, x);
        if (!fn->parameters.len && x->binding && x->binding->annotation) {
            fn->parameters = x->binding->annotation->parameters;
            fn->variables = x->binding->annotation->variables;
        }
        each (i, x->parts) {
            Node *branch = part(x, i);
            Scope *inner = nested(fn, x);
            each (j, branch->needs) {
                Node *service = branch->needs.items[j];
                resolve_type(r, fn, service->annotation);
                declare(r, inner, service, NULL);
            }
            declare(r, inner, part(branch, 0), NULL);
            pattern(r, inner, part(branch, 0));
            resolve_type(r, inner, branch->annotation);
            expression(r, inner, part(branch, 1));
        }
        break;
    }
    case BLOCK: {
        Scope *inner = nested(scope, scope->fn);
        block(r, inner, x);
        break;
    }
    case MACRO:
        x->binding = find(r, scope, x, x->name, false);
        if (same(x->binding->name, "if") && same(x->binding->module->path, "std/core")) {
            x->name = "if";
            x->binding = NULL;
            expression(r, scope, part(x, 0));
        } else {
            macro_arguments(r, scope, x);
            Pending item = {x, scope, r.statement};
            push(*r.calls, item);
        }
        break;
    case QUOTE: {
        Node *value = quotation(r, scope, part(x, 0), true);
        value->point = x->point;
        value->label = x->label;
        value->key_place = x->key_place;
        value->rest = x->rest;
        *x = *value;
        expression(r, scope, x);
        break;
    }
    case FROZEN:
        each (i, x->needs) expression(r, scope, x->needs.items[i]);
        break;
    case INSERT:
        error(at(x), "7.2", "An insertion requires a template.");
    default:
        each (i, x->parts) expression(r, scope, part(x, i));
    }
}

static void resolve_call(Resolver r, Pending call);

// These names go into a C prototype or a pkg-config argument. Check the
// decoded literal before converting any code unit to a byte [6.1].
static Text external_name(Node *x, bool library) {
    if (x->form != LITERAL || x->token.kind != STRING || x->arguments.len)
        error(at(x), "6.1", "Expected a string literal for the %s.", library ? "library" : "C symbol");
    Units units = unescape(x->token);
    if (!units.len) error(at(x), "6.1", "A %s cannot be empty.", library ? "library name" : "C symbol");
    char *name = alloc(units.len + 1);
    each (i, units) {
        unsigned c = units.items[i];
        bool letter = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
        bool digit = c >= '0' && c <= '9';
        if (library ? !(letter || digit || c == '+' || (i && (c == '.' || c == '-'))) : !(letter || (i && digit)))
            error(at(x), "6.1", "Invalid %s.", library ? "library name" : "C symbol");
        name[i] = (char) c;
    }
    return name;
}

// Expand before checking bodies so a macro can call an external function.
// Source and definitions produced by macros both pass through here.
static void external(Module *m, Node *target, Node *call) {
    Node *type = target->annotation, *args = part(call, 0);
    if (target->form != VAR || target->token.kind != NAME || !type || type->form != ARROW)
        error(at(target), "6.1", "An external declaration needs a name and a function type.");
    if (call->arguments.len) error(at(call), "6.1", "Declare type parameters in the function type.");
    if (!args->parts.len || part(args, 0)->label) error(at(call), "6.1", "Expected a C symbol as the first argument.");
    bool pure = false, specified = false;
    each (i, args->parts) {
        Node *arg = part(args, i);
        if (arg->rest != SINGLE) error(at(arg), "6.1", "An argument to @extern cannot be spread.");
        if (!i)
            call->name = external_name(arg, false);
        else if (!arg->label) {
            Text library = external_name(arg, true);
            if (index_of(m->libraries, library) < 0) push(m->libraries, library);
        } else {
            if (!same(arg->label, "pure") || specified) error(at(arg), "6.1", "Expected a single 'pure' argument.");
            Node *fn = arg->form == CALL ? part(arg, 0) : NULL;
            if (!fn || fn->form != VAR || fn->arguments.len || arg->arguments.len || part(arg, 1)->parts.len ||
                (!same(fn->name, "#True") && !same(fn->name, "#False")))
                error(at(arg), "6.1", "Expected #True() or #False() for 'pure'.");
            pure = same(fn->name, "#True");
            specified = true;
        }
    }
    call->form = FOREIGN;
    if (!pure) {
        each (i, type->needs)
            if (atom(type->needs.items[i], "#Foreign")) return;
        push(type->needs, node(NAMED, call->token, "#Foreign"));
    }
}

static void declarations(Resolver r, Scope *scope, Node *b) {
    each (i, b->parts) {
        Node *s = part(b, i);
        if (scope == &r.m->scope) r.statement = s;
        if (s->form == DEFINE) declare(r, scope, s, NULL);
        if (s->form == BIND) {
            Node *target = part(s, 0), *value = part(s, 1);
            if (scope == &r.m->scope && value->form == MACRO && same(value->name, "extern"))
                external(r.m, target, value);
            declare(r, scope, target, target->form == VAR ? value : NULL);
            if (target->form == VAR && (value->form == FUNCTION || value->form == FOREIGN)) value->binding = target;
        }
    }
}

static void resolve_item(Resolver r, Scope *scope, Node *s) {
    if (s->form == DEFINE)
        resolve_type(r, scope, part(s, 0));
    else if (s->form == BIND) {
        pattern(r, scope, part(s, 0));
        expression(r, scope, part(s, 1));
    } else
        expression(r, scope, s);
}

static void definitions(Resolver r, Scope *scope, Node *s) {
    s->definitions = true;
    expression(r, scope, s);
    if (!s->binding) error(at(s), "7.1", "Expected definitions.");
    resolve_call(r, (Pending) {s, scope, r.statement});
    declarations(r, scope, s);
}

static void block(Resolver r, Scope *scope, Node *b) {
    if (scope != &r.m->scope) declarations(r, scope, b);
    each (i, b->parts) {
        Node *s = part(b, i);
        if (scope == &r.m->scope) r.statement = s->form == MACRO ? NULL : s;
        if (scope == &r.m->scope && s->form == MACRO) {
            GUARD(definitions(r, scope, s), s->invalid = true);
            if (s->invalid) continue;
            Nodes expanded = {0};
            for (int j = 0; j < i; j++) push(expanded, part(b, j));
            each (j, s->parts) push(expanded, part(s, j));
            for (int j = i + 1; j < b->parts.len; j++) push(expanded, part(b, j));
            b->parts = expanded;
            i--;
            continue;
        }
        if (r.statement) {
            GUARD(resolve_item(r, scope, s), r.statement->invalid = true);
        } else
            resolve_item(r, scope, s);
    }
    type_groups(b);
    check_recursion(b);
}

static void dependency(Resolver r, Node *x, Node *owner, Scope *scope, Nodes *seen) {
    if (!x) return;
    if (x == owner) error(at(owner), "7.1", "The compile-time call depends on itself.");
    if (x->form == MACRO && x->binding) {
        each (i, *r.calls)
            if (r.calls->items[i].macro == x) resolve_call(r, r.calls->items[i]);
        if (x->form == MACRO) error(at(owner), "7.1", "The compile-time call depends on a later definition.");
    }
    if (x->form == VAR || x->form == GET) {
        Node *b = x->binding;
        if (!b) return;
        if (!b->global) {
            for (Scope *s = scope; s; s = s->outer)
                each (i, s->bindings)
                    if (s->bindings.items[i] == b)
                        error(at(x), "7.1", "The local name '%s' has no value at compile time.", b->name);
            return;
        }
        if (b->statement && invalid_reference(b->statement)) longjmp(*recovery, 1);
        earlier(owner, b);
        each (i, *seen)
            if (seen->items[i] == b) return;
        push(*seen, b);
        dependency(r, b->value, owner, scope, seen);
        return;
    }
    dependency(r, x->guard, owner, scope, seen);
    dependency(r, x->fallback, owner, scope, seen);
    each (i, x->parts) dependency(r, part(x, i), owner, scope, seen);
}

static void resolve_call(Resolver r, Pending call) {
    Node *x = call.macro;
    r.statement = call.statement;
    if (x->form != MACRO) return;
    if (x->checking) error(at(x), "7.1", "Circular compile-time call.");
    if (x->binding->statement && invalid_reference(x->binding->statement)) longjmp(*recovery, 1);
    x->checking = true;
    Nodes seen = {0};
    dependency(r, x->binding->value, x, call.scope, &seen);
    dependency(r, part(x, 0), x, call.scope, &seen);
    Node *value = evaluate_call(r.p, r.m, x);
    value->point = x->point;
    value->definitions = x->definitions;
    value->key_place = x->key_place;
    value->label = x->label;
    value->key_place = x->key_place;
    value->rest = x->rest;
    *x = *value;
    if (x->form != FROZEN && !value->definitions) expression(r, call.scope, x);
}

// A qualified prelude import introduces only an alias. Expand its macros
// when the alias is used. Explicit imports and their dependencies are eager.
static void resolve_module(Program *p, Module *m) {
    if (m->resolved) return;
    m->resolved = true;
    each (i, m->imports) {
        Import *im = &m->imports.items[i];
        if (im->module && (m != p->prelude || im->names.len)) resolve_module(p, im->module);
    }
    Calls calls = {0};
    Resolver r = {p, m, m != p->foundation && strncmp(m->path, "std/", 4), &calls, NULL};
    Scope *builtin = alloc(sizeof(Scope)), *imports = alloc(sizeof(Scope));
    if (m != p->foundation) builtin->outer = &p->foundation->scope;
    if (r.implicit) builtin->implicit = p;
    imports->outer = builtin;
    if (m != p->prelude || (p->project && same(p->project->name, "std"))) use(m, imports);
    m->scope.outer = imports;
    block(r, &m->scope, m->body);
    each (j, calls) {
        if (j >= 4096) error(at(calls.items[j].macro), "7.1", "Too many nested macro invocations.");
        Node *s = calls.items[j].statement;
        if (calls.items[j].macro->invalid || (s && invalid_reference(s))) continue;
        GUARD(resolve_call(r, calls.items[j]), if (s) s->invalid = true);
    }
    each (k, m->exports) {
        Text name = m->exports.items[k];
        Node *t = local(&m->scope, name);
        if (!t) t = local(imports, name);
        if (!t && m->damaged) continue;
        if (!t) error(at(m->body), "3.14", "Undefined export '%s'.", name);
        if (index_of(m->open, name) >= 0 && !t->constructor)
            error(at(t), "3.14", "Only a nominal type has a constructor to export.");
        mention(r, t, name, index_of(m->open, name) >= 0, at(m->body));
    }
}

// Quotation in std/core already needs the declaration of arrays.of, even
// though arrays itself imports core. Collect names before resolving bodies.
static void declare_loaded(Program *p) {
    each (i, p->order) {
        Module *m = p->order.items[i];
        if (m->declared) continue;
        m->declared = true;
        declarations((Resolver) {.p = p, .m = m}, &m->scope, m->body);
    }
}

void resolve(Program *p) {
    declare_loaded(p);
    resolve_module(p, p->foundation);
    resolve_module(p, p->host);
    resolve_module(p, p->prelude);
    each (i, p->order) {
        Module *m = p->order.items[i];
        if ((p->project && same(p->project->name, "std")) || strncmp(m->path, "std/", 4) || m == p->main ||
            m == p->runner)
            resolve_module(p, m);
    }
    each (i, p->tests) resolve_module(p, p->tests.items[i]);
    if (p->testing) resolve_module(p, p->testing);
}

// Follow references from exports and entry points, including cycles. An
// unreferenced pair of mutually recursive functions has no root.
static void mark(Node *statement) {
    if (!statement || statement->marked) return;
    statement->marked = true;
    each (i, statement->references) {
        Node *target = statement->references.items[i];
        target->mentioned = true;
        mark(target->statement);
    }
}

void unused_names(Program *p, Module *m) {
    each (i, m->imports) {
        Import *im = &m->imports.items[i];
        if (!im->used && !im->mentions.len) error(im->origin.at, "3.14", "Nothing from '%s' is used.", im->path);
        each (k, im->names) {
            Text name = im->names.items[k];
            if (index_of(im->mentions, name) < 0)
                error(im->origin.at, "3.14", "'%s' is imported and never used.", name);
        }
    }
    if (!*m->path) return;
    each (i, m->scope.bindings) {
        Node *x = m->scope.bindings.items[i];
        if (x->mentioned || (p->main == m && same(x->name, "main")) || same(x->name, "to_source") ||
            (x->value && x->value->form == FOREIGN)) {
            mark(x->statement);
            x->mentioned = true;
        }
    }
    each (i, m->body->parts) {
        Node *s = part(m->body, i);
        if (!s->binds) mark(s);
    }
    each (i, m->scope.bindings) {
        Node *x = m->scope.bindings.items[i];
        if (!x->mentioned && !x->generated) error(at(x), "3.14", "'%s' is neither exported nor used.", x->name);
    }
}

// Read a type in the environment visible at the end of a module.
Node *annotation(Program *p, Module *m, Text source) {
    Node *block = parse_statements(fmt("Expected = %s", source));
    if (block->parts.len != 1) error(at(block), "3.5", "Expected one type.");
    Node *type = part(part(block, 0), 0);
    resolve_type((Resolver) {.p = p, .m = m, .implicit = true}, &m->scope, type);
    return type;
}
