// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// Check every edge in a group, including references in needs. A type
// argument involving a parameter may only pass it through unchanged.
bool mentions(Node *t, Names parameters) {
    if (!t) return false;
    if (t->form == NAMED && !t->binding && index_of(parameters, t->name) >= 0) return true;
    each (i, t->needs)
        if (mentions(t->needs.items[i], parameters)) return true;
    each (i, t->parts)
        if (mentions(part(t, i), parameters)) return true;
    each (i, t->arguments)
        if (mentions(t->arguments.items[i], parameters)) return true;
    return false;
}

static void recursion(Node *def, Node *t) {
    if (!def->group || !t) return;
    if (t->form == NAMED && t->binding && t->binding->group == def->group) {
        Names parameters = part(def, 0)->parameters;
        each (i, t->arguments) {
            Node *arg = t->arguments.items[i];
            if (!arg || !mentions(arg, parameters)) continue;
            if (arg->row && arg->parts.len == 1 && part(arg, 0)->rest == POSITIONS && i < parameters.len &&
                atom(part(arg, 0), parameters.items[i]))
                continue;
            if (arg->form != NAMED || arg->binding || index_of(parameters, arg->name) < 0)
                error(at(arg), "4.2", "A recursive type argument cannot grow.");
        }
    }
    each (i, t->parts) recursion(def, part(t, i));
    each (i, t->needs) recursion(def, t->needs.items[i]);
    each (i, t->arguments) recursion(def, t->arguments.items[i]);
}

void check_recursion(Node *block) {
    each (i, block->parts) {
        Node *d = part(block, i);
        if (d->form == DEFINE && !d->invalid) recursion(d, part(d, 0));
    }
}

static bool data_parameter(Node *t, Text name) {
    if (!t) return false;
    if (t->form == NAMED && !t->binding && same(t->name, name)) return true;
    each (i, t->needs)
        if (!t->needs.items[i]->rest && data_parameter(t->needs.items[i], name)) return true;
    each (i, t->arguments)
        if (data_parameter(t->arguments.items[i], name)) return true;
    each (i, t->parts)
        if ((!t->row || part(t, i)->rest != POSITIONS) && data_parameter(part(t, i), name)) return true;
    return false;
}

void parameter_kinds(Node *t, Names parameters, Place site) {
    each (i, parameters) {
        Text name = parameters.items[i];
        if (need_parameter(t, name) && data_parameter(t, name))
            error(site, "4.6", "'%s' cannot stand for both a type and a list of services.", name);
    }
}

static void valid_type(Node *t, bool definition) {
    if (!t) return;
    if (!definition && t->form != ARROW && t->form != BOTH && t->parameters.len && !t->arguments.len)
        error(at(t), "4.2", "This generic type needs type arguments.");
    if (t->arguments.len && t->form != NAMED && t->parameters.len != t->arguments.len)
        error(at(t), "4.2", "Wrong number of type arguments.");
    if (t->form == BOTH && !overlaps(part(t, 0), part(t, 1))) error(at(t), "4.1", "The intersection has no values.");
    if (t->form == EXCEPT && !unknown(part(t, 0)) && !unknown(part(t, 1)) && fits(part(t, 0), part(t, 1)))
        error(at(t), "4.1", "The difference has no values.");
    parameter_kinds(t, t->parameters, at(t));
    if (t->form == KEYS && !t->row) {
        bool labels = false, positions = false;
        each (i, t->parts) {
            Node *item = part(t, i);
            if (labels) error(at(item), "3.8", "The other labels must come last.");
            if (positions && !item->label && item->rest != LABELS)
                error(at(item), "3.8", "A position cannot follow the remaining positions.");
            if (item->rest == LABELS || item->rest == OTHERS) labels = true;
            if (item->rest == POSITIONS) positions = true;
        }
    }
    if (t->form == ARROW) {
        Node *input = part(t, 0);
        each (i, input->parts) {
            Node *item = part(input, i);
            if (item->fallback && !item->label && !item->parameter)
                error(at(item), "4.16", "Only a named position or label can be optional.");
        }
    }
    each (i, t->arguments) valid_type(t->arguments.items[i], false);
    each (i, t->parts) valid_type(part(t, i), false);
    each (i, t->needs) valid_type(t->needs.items[i], false);
}

// A function may refer to later values. Only a use of the function from a binding makes the
// dependencies of the function dependencies of the binding itself.
static void before(Node *x, Node *block, int index) {
    if (!x || x->form == QUOTE) return;
    if ((x->form == VAR || x->form == GET) && x->binding) {
        Node *target = x->binding;
        if (target->value && target->value->form == FUNCTION) {
            bool here = false;
            each (j, block->parts) {
                Node *s = part(block, j);
                if (s->form == BIND && part(s, 0) == target) here = true;
            }
            if (here && !target->checking) {
                target->checking = true;
                before(target->value, block, index);
                target->checking = false;
            }
        } else {
            for (int i = index; i < block->parts.len; i++) {
                Node *s = part(block, i);
                if (s->form == BIND && part(s, 0) == target)
                    error(at(x), "3.11", "'%s' is used before it has a value.", target->name);
            }
        }
    }
    before(x->guard, block, index);
    before(x->fallback, block, index);
    each (i, x->parts) before(part(x, i), block, index);
}

static void validate(Node *x) {
    if (!x || x->invalid) return;
    if (x->form == DEFINE) {
        check_alias(x);
        valid_type(part(x, 0), true);
        return;
    }
    valid_type(x->annotation, false);
    if (x->form == BLOCK) groups(x);
    if (x->form == BLOCK)
        each (i, x->parts) {
            Node *s = part(x, i);
            if (s->form == BIND && part(s, 1)->form != FUNCTION) before(part(s, 1), x, i);
            if (s->form != BIND && s->form != DEFINE) before(s, x, i);
        }
    each (i, x->parts) validate(part(x, i));
    each (i, x->needs) validate(x->needs.items[i]);
    validate(x->fallback);
    validate(x->guard);
}

void validate_module(Module *m) {
    validate(m->body);
    Node *source = lookup(&m->scope, "to_source");
    if (!source || source->module != m || (source->statement && source->statement->invalid)) return;
    Node *fn = source->value;
    if (!fn || fn->form != FUNCTION) error(at(source), "5.8", "'to_source' must be a function.");
    each (i, fn->parts) {
        Node *branch = part(fn, i), *keys = part(branch, 0);
        if (branch->needs.len || keys->guard || keys->parts.len != 1)
            error(at(branch), "5.8", "'to_source' must take one argument and need no services.");
        Node *item = part(keys, 0);
        Node *constructor = item->annotation ? item->annotation->binding : item->binding;
        if (!constructor || !constructor->constructor || constructor->module != m)
            error(at(item), "5.8", "The constructor must be defined in this module.");
        each (k, item->parts)
            if (part(item, k)->form != VAR || part(item, k)->annotation)
                error(at(item), "5.8", "'to_source' must accept every value of the type.");
        if (branch->annotation && !fits(branch->annotation, named("String")))
            error(at(branch), "5.8", "'to_source' must return String.");
    }
}
