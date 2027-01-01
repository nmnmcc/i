// SPDX-License-Identifier: GPL-3.0-or-later
#include "syntax.h"

// Only the compiler writes these references. A binding in the caller must never capture
// a constructor, an array or bytes that have crossed the compile-time boundary.
static void bind_data(Program *p, Node *x) {
    // Negative finite numbers parse as literals. The sole operation in
    // serialized data is the sign of -math.infinity.
    if (x->form == OP && same(x->name, "negate")) x->numeric = FLOAT;
    if (x->form == VAR && !strncmp(x->name, "#C", 2)) {
        int number = atoi(x->name + 2);
        each (i, p->globals) {
            Node *target = p->globals.items[i];
            if (target->constructor == number) {
                x->binding = target;
                x->name = target->name;
                return;
            }
        }
        fatal("Unknown constructor in the result of expansion.");
    }
    if (x->form == GET && part(x, 0)->form == VAR) {
        Text module = part(x, 0)->name;
        Text path = fmt("std/%s/%s", same(module, "arrays") ? "collections" : "data", module);
        each (i, p->modules) {
            Module *m = p->modules.items[i];
            if (same(m->path, path)) x->binding = lookup(&m->scope, x->name);
        }
        if (!x->binding) fatal("Unknown reference '%s.%s' in the result of expansion.", module, x->name);
        return;
    }
    if (x->form == VAR) error(at(x), "7.1", "Unexpected name '%s' in data.", x->name);
    each (i, x->parts) bind_data(p, part(x, i));
}

Node *evaluate_call(Program *p, Module *m, Node *macro) {
    Token t = macro->token;
    Node *fn = node(VAR, t, macro->binding->name);
    fn->binding = macro->binding;
    fn->arguments = macro->arguments;
    Node *call = binary(CALL, t, fn, part(macro, 0));
    Node *type = check_call(p, m, call);
    Node *branch = binary(BRANCH, t, node(KEYS, t, NULL), call);
    Node *action = unary(FUNCTION, t, branch);
    Module result = {.file = m->file, .path = ""};
    Text data = evaluate(p, m, action);
    if (!strncmp(data, "syntax\n", 7)) return read_syntax(data + 7, t, ++p->serial, macro->definitions);
    parse(&result, data);
    if (result.body->parts.len != 1 || part(result.body, 0)->form != BIND)
        error(at(macro), "7.1", "Invalid compile-time result.");
    Node *value = part(part(result.body, 0), 1);
    bind_data(p, value);
    if (macro->definitions) error(at(macro), "7.1", "Expected the syntax of a list of definitions.");
    Node *frozen = unary(FROZEN, t, value);
    frozen->annotation = type;
    return frozen;
}

typedef struct {
    Token t;
    Node *syntax, *array, *frozen;
} Quotation;

static Node *reference(Token t, Node *binding) {
    Node *var = node(VAR, t, binding->name);
    var->binding = binding;
    return var;
}

static Node *string(Token t, Text text) {
    t.kind = STRING;
    t.text = fmt("\"%s\"", text);
    return node(LITERAL, t, t.text);
}

static Node *lower(Quotation q, Syntax *s) {
    if (s->insert) {
        push(q.frozen->needs, s->insert);
        return s->insert;
    }
    Token t = q.t;
    Node *args = node(KEYS, t, NULL), *children = node(KEYS, t, NULL);
    push(args->parts, string(t, s->kind));
    push(args->parts, s->literal.text ? node(LITERAL, s->literal, s->literal.text) : string(t, s->text));
    each (i, s->children) push(children->parts, lower(q, s->children.items[i]));
    push(args->parts, binary(CALL, t, reference(t, q.array), children));
    return binary(CALL, t, reference(t, q.syntax), args);
}

Node *quote_syntax(Program *p, Token t, Syntax *s) {
    Quotation q = {.t = t, .syntax = lookup(&p->foundation->scope, "#Syntax"), .frozen = node(FROZEN, t, NULL)};
    each (i, p->modules) {
        Module *m = p->modules.items[i];
        if (same(m->path, "std/collections/arrays")) q.array = lookup(&m->scope, "of");
    }
    if (!q.syntax || !q.array) error(t.at, "7.1", "Templates require the definitions of #Syntax and arrays.of.");
    q.frozen->annotation = named("#Syntax");
    q.frozen->annotation->binding = q.syntax;
    push(q.frozen->parts, lower(q, s));
    return q.frozen;
}

// The inverse of lower, for the closed syntax arguments of a compile-time
// call. Send data separately so every invocation of a macro can use the
// same compiled function. Templates with insertions still evaluate in i.
static void write_input(Buffer *out, Node *value) {
    Node *args = part(value, 1);
    Node *children = part(part(args, 2), 1);
    writef(out, "-1 0 %d\n%s\n%s\n", children->parts.len, part(args, 0)->name, part(args, 1)->name);
    each (i, children->parts) write_input(out, part(children, i));
}

Text syntax_inputs(Program *p, Node *action) {
    Node *args = part(part(part(action, 0), 1), 1);
    Node *syntax = lookup(&p->foundation->scope, "#Syntax");
    Buffer inputs = {0};
    each (i, args->parts) {
        Node *x = part(args, i);
        if (x->form != FROZEN || x->needs.len || x->annotation->binding != syntax) continue;
        write_input(&inputs, part(x, 0));
        x->form = INPUT;
        x->parts = (Nodes) {0};
    }
    return inputs.data;
}
