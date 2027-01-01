// SPDX-License-Identifier: GPL-3.0-or-later
// The portable text of compiler/core. Use the same checked bindings,
// field order and entry points as the C writer. No addresses, timestamps
// or generated C identifiers enter this format.
#include "compiler.h"
#include <limits.h>

typedef struct {
    Program *program;
    Nodes bindings, tests;
    Names names;
    int serial;
} Writer;

static Text string(Text s) { return quoted(s, s + strlen(s)); }

static Text optional(Text value) { return value ? fmt("(Some %s)", value) : "None"; }

static Text array(Buffer items) { return fmt("(Array%s)", items.data ? items.data : ""); }

static Text flag(bool yes) { return yes ? "True" : "False"; }

static Text field_key(Node *item, int position) { return item->label ? string(item->label) : fmt("%d", position); }

static Text fresh(Writer *w, Text name) { return string(fmt("%s.%d", name, ++w->serial)); }

static Text symbol(Writer *w, Node *binding) {
    each (i, w->bindings)
        if (w->bindings.items[i] == binding) return w->names.items[i];
    Text key = binding->global && binding->module && *binding->module->path
                   ? fmt("%s~%s", binding->name, binding->module->path)
                   : binding->name;
    Text name = fresh(w, key);
    push(w->bindings, binding);
    push(w->names, name);
    return name;
}

static Text site(Writer *w, Node *x) {
    Place p = at(x);
    each (i, w->program->order)
        if (same(w->program->order.items[i]->file, p.file)) return fmt("(Place %d %d %d)", i, p.line, p.column);
    return "(Place -1 0 0)";
}

static Text test(Writer *w, Node *type);

static Text set_test(Writer *w, int constructor, Node *keys) {
    KeyLayout layout = key_layout(keys);
    Text positions = NULL, labels = NULL;
    Buffer parts = {0};
    each (i, layout.fields) {
        Node *item = layout.fields.items[i];
        Text question = test(w, item);
        if (item->rest == POSITIONS)
            positions = question;
        else if (item->rest == LABELS)
            labels = question;
        else
            writef(&parts, " (%s %s)", field_key(item, i), question);
    }
    if (layout.rest & 4) positions = labels = "(Anything)";
    return fmt("(IsSet %d %s %s %s)", constructor, array(parts), optional(positions), optional(labels));
}

static Text test(Writer *w, Node *type) {
    if (!type) return "(Anything)";
    switch (type->form) {
    case LITERAL:
        return fmt("(IsLiteral %s)", type->name);
    case ARROW:
        return "(IsFunction)";
    case CHOICE:
    case BOTH:
    case EXCEPT: {
        Text left = test(w, part(type, 0)), right = test(w, part(type, 1));
        if (type->form == EXCEPT) right = fmt("(Not %s)", right);
        return fmt("(%s (Array %s %s))", type->form == CHOICE ? "AnyOf" : "AllOf", left, right);
    }
    case KEYS:
        return set_test(w, 0, type);
    case NAMED: {
        if (atom(type, "Array")) return fmt("(IsArray %s)", test(w, type->arguments.items[0]));
        if (atom(type, "Never")) return "(Nothing)";
        if (atom(type, "Int") || atom(type, "Float") || atom(type, "String") || atom(type, "Bytes") ||
            atom(type, "Handle") || atom(type, "Data"))
            return fmt("(Is%s)", type->name);
        if (!type->binding) return "(Anything)";
        // Register an alias before traversing its body. Recursive uses
        // refer to the same question, including instantiated arguments.
        each (i, w->tests)
            if (equal_type(w->tests.items[i], type)) return fmt("(Named \"t%d\")", i);
        push(w->tests, type);
        return fmt("(Named \"t%d\")", w->tests.len - 1);
    }
    default:
        error(at(type), "4.8", "This type cannot be tested at run time.");
    }
}

static Text expression(Writer *w, Node *x);

static Text pattern(Writer *w, Node *x, Names names, Node *gate, bool certain) {
    if (!x) return "(Ignore)";
    if (x->form == LITERAL) return fmt("(Equal %s)", x->name);
    if (x->form == VAR) {
        Text name = x->name[0] == '_' ? NULL : symbol(w, x);
        if (certain || (!gate && !x->annotation)) return name ? fmt("(Name %s)", name) : "(Ignore)";
        Text question = test(w, gate ? gate : x->annotation);
        if (x->rest == POSITIONS) question = fmt("(IsSet 0 (Array) (Some %s) None)", question);
        if (x->rest == LABELS) question = fmt("(IsSet 0 (Array) None (Some %s))", question);
        return fmt("(Is %s %s)", optional(name), question);
    }
    Node *def = x->binding, *keys = def ? part(def, 0) : x;
    KeyLayout layout = key_layout(keys);
    int *dest = def ? destinations(x, names, keys) : NULL;
    Buffer parts = {0};
    Text positions = NULL, labels = NULL;
    bool exact = !layout.rest;
    each (i, layout.fields) {
        Node *field = layout.fields.items[i], *item = field;
        if (def)
            each (k, keys->parts)
                if (part(keys, k) == field) item = dest[k] < 0 ? NULL : part(x, dest[k]);
        Node *expected = x->inferred ? key(x->inferred, i, field->label) : NULL;
        Text inner = pattern(w, item, item ? position_names(item) : (Names) {0}, expected, certain);
        if (field->rest == POSITIONS)
            positions = inner;
        else if (field->rest == LABELS)
            labels = inner;
        else {
            Text label = !def && i < names.len ? names.items[i] : NULL;
            Text fallback = item && item->fallback ? expression(w, item->fallback) : NULL;
            if (label || fallback) exact = false;
            writef(&parts, " (Part %s %s %s %s)", field_key(field, i), optional(label ? string(label) : NULL), inner,
                   optional(fallback));
        }
    }
    return fmt("(Keys %d %s %s %s %s %s)", def ? def->constructor : 0, array(parts), optional(positions),
               optional(labels), flag(layout.rest & 4), flag(exact));
}

static Text constructor(Writer *w, Node *x, Node *def) {
    KeyLayout layout = key_layout(part(def, 0));
    Buffer parts = {0}, items = {0};
    each (i, layout.fields) {
        Node *field = layout.fields.items[i];
        Text name = fresh(w, field->label ? field->label : "value");
        Text key = field_key(field, i);
        writef(&parts, " (Part %s None (Name %s) None)", key, name);
        if (field->label)
            writef(&items, " (Field %s (Variable %s))", key, name);
        else
            writef(&items, " (Element (Variable %s))", name);
    }
    return fmt("(Function %s %s (Array (Branch (Keys 0 %s None None False True) None (Array) (Set %d %s))))",
               site(w, x), string(def->name), array(parts), def->constructor, array(items));
}

static Text function(Writer *w, Node *x) {
    Names names = position_names(x);
    Buffer branches = {0};
    each (i, x->parts) {
        Node *branch = part(x, i), *args = part(branch, 0);
        Buffer services = {0};
        each (k, branch->needs) {
            Node *service = branch->needs.items[k];
            if (service->name[0] == '_') continue;
            Node *t = expand(service->annotation);
            writef(&services, " (%s %d)", symbol(w, service), t->binding->constructor);
        }
        bool certain = (x->parts.len == 1 && !args->guard) || (i == x->parts.len - 1 && args->exhaustive);
        Text input = pattern(w, args, names, NULL, certain);
        Text guard = args->guard ? expression(w, args->guard) : NULL;
        Text body = expression(w, part(branch, 1));
        writef(&branches, " (Branch %s %s %s %s)", input, optional(guard), array(services), body);
    }
    return fmt("(Function %s %s %s)", site(w, x), string(x->binding ? x->binding->name : "lambda"), array(branches));
}

static Text statement(Writer *w, Node *s) {
    if (s->form == DEFINE) return NULL;
    if (s->form != BIND) return fmt("(Run %s)", expression(w, s));
    Node *target = part(s, 0), *v = part(s, 1);
    if (v->form == FOREIGN) return NULL;
    Text pat = pattern(w, target, position_names(target), NULL, true);
    return fmt("(Bind %s %s)", pat, expression(w, v));
}

static Text spread_keys(Node *type) {
    Node *t = fixed_keys(type);
    if (!t) return NULL;
    KeyLayout layout = key_layout(t);
    Buffer parts = {0};
    each (i, layout.fields) {
        Node *item = layout.fields.items[i];
        writef(&parts, " %s", field_key(item, i));
    }
    return array(parts);
}

static Text set(Writer *w, Node *x, int id) {
    Buffer items = {0};
    each (i, x->parts) {
        Node *item = part(x, i);
        Text value = expression(w, item);
        if (item->rest != SINGLE)
            writef(&items, " (Spread %s %s)", value, optional(spread_keys(item->inferred)));
        else if (item->label)
            writef(&items, " (Field %s %s)", string(item->label), value);
        else
            writef(&items, " (Element %s)", value);
    }
    return fmt("(Set %d %s)", id, array(items));
}

// Lower the three short-circuit operations to ordinary branches. The
// unselected expression stays in a branch body and cannot be evaluated.
static Text conditional(Writer *w, Node *x, Node *args, Node *yes, Node *no) {
    Text place = site(w, x);
    Text condition = expression(w, part(args, 0));
    Text left = yes ? expression(w, yes) : "(Set 1 (Array))";
    Text right = no ? expression(w, no) : "(Set 2 (Array))";
    return fmt(
        "(Call %s (Function %s \"if\" (Array"
        " (Branch (Keys 0 (Array (Part 0 None (Keys 1 (Array) None None False True) None)) None None False True) None (Array) %s)"
        " (Branch (Keys 0 (Array (Part 0 None (Keys 2 (Array) None None False True) None)) None None False True) None (Array) %s)))"
        " (Set 0 (Array (Element %s))))",
        place, place, left, right, condition);
}

static Text variable(Writer *w, Node *target) {
    if (target->value && target->value->form == FOREIGN) return fmt("(Primitive %s)", string(target->value->name));
    return fmt("(Variable %s)", symbol(w, target));
}

static Text expression(Writer *w, Node *x) {
    switch (x->form) {
    case FROZEN:
        return expression(w, part(x, 0));
    case LITERAL:
        return fmt("(Constant %s)", x->name);
    case VAR:
    case GET:
        if (!x->binding)
            return fmt("(Get %s %s)", expression(w, part(x, 0)), x->token.kind == INT ? x->name : string(x->name));
        if (x->binding->constructor) return constructor(w, x, x->binding);
        return variable(w, x->binding);
    case KEYS:
        return set(w, x, 0);
    case FUNCTION:
        return function(w, x);
    case BLOCK: {
        Buffer statements = {0};
        for (int i = 0; i < x->parts.len - 1; i++) {
            Text s = statement(w, part(x, i));
            if (s) writef(&statements, " %s", s);
        }
        Text last = expression(w, part(x, x->parts.len - 1));
        return statements.len ? fmt("(Block %s %s)", array(statements), last) : last;
    }
    case CALL: {
        Node *f = part(x, 0), *args = part(x, 1);
        if ((f->form == VAR || f->form == GET) && f->binding && f->binding->constructor)
            return set(w, args, f->binding->constructor);
        Text fn = expression(w, f);
        return fmt("(Call %s %s %s)", site(w, x), fn, set(w, args, 0));
    }
    case OP:
        if (same(x->name, "&&")) return conditional(w, x, x, part(x, 1), NULL);
        if (same(x->name, "||")) return conditional(w, x, x, NULL, part(x, 1));
        return fmt("(Call %s (Primitive %s) %s)", site(w, x), string(x->name), set(w, x, 0));
    case PROVIDE: {
        Text body = expression(w, part(x, 0));
        return fmt("(Provide %s %s)", body, set(w, part(x, 1), 0));
    }
    case MACRO: {
        Node *args = part(x, 0);
        return conditional(w, x, args, part(args, 1), part(args, 2));
    }
    default:
        error(at(x), "7.2", "Unexpected syntax in the core program.");
    }
}

void write_core(Program *p, EntryPoints entry, FILE *out) {
    Writer w = {.program = p};
    Buffer statements = {0}, tests = {0}, constructors = {0}, files = {0};
    each (i, p->order) {
        Module *m = p->order.items[i];
        char absolute[PATH_MAX];
        Text path = m->file;
        if (m == p->foundation || !strncmp(m->path, "std/", 4))
            path = m->path;
        else if (realpath(path, absolute))
            path = absolute;
        writef(&files, " %s", string(path));
        if (!m->resolved) continue;
        each (j, m->body->parts) {
            Node *s = part(m->body, j);
            if (s->form != BIND || (!s->reachable && !part(s, 0)->reachable)) continue;
            Text line = statement(&w, s);
            if (line) writef(&statements, "\n%s", line);
        }
    }
    each (i, p->globals) {
        Node *def = p->globals.items[i];
        if (!def->constructor) continue;
        Node *source = entry.sources[def->constructor];
        writef(&constructors, " (Constructor %d %s %s)", def->constructor, string(def->name),
               optional(source ? symbol(&w, source) : NULL));
    }
    // A question may add further questions, but not itself.
    each (i, w.tests) {
        Node *t = w.tests.items[i];
        Text body = t->binding->constructor ? set_test(&w, t->binding->constructor, structure(t)) : test(&w, expand(t));
        writef(&tests, " (\"t%d\" %s)", i, body);
    }
    Text run = variable(&w, entry.run), main = variable(&w, entry.main);
    fprintf(out,
            "(Program %s %s %s (Array%s) "
            "(Provide (Call %s %s (Set 0 (Array (Element %s)))) (Set 0 (Array (Element (Set 4 (Array)))))))\n",
            array(files), array(constructors), array(tests), statements.data ? statements.data : "",
            site(&w, entry.main), run, main);
}
