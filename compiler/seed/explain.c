// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// Give the name of the parameter the caller sees. Only add a module
// qualifier when two different types have the same spelling.
static Text qualified(Node *type, Module *here) {
    Node *def = type->binding;
    if (!type->name || !def || !def->module || def->module == here || !def->module->path || strchr(type->name, '.'))
        return describe(type);
    Text path = def->module->path;
    Text slash = strrchr(path, '/');
    Text alias = slash ? slash + 1 : path;
    if (here)
        each (i, here->imports) {
            Import *im = &here->imports.items[i];
            if (im->module == def->module && im->alias) alias = im->alias;
        }
    return *alias ? fmt("%s.%s", alias, describe(type)) : describe(type);
}

Text group_hint(Node *given, Node *wanted) {
    if (given->form == KEYS && !given->binding && given->parts.len == 1 && !part(given, 0)->label &&
        !part(given, 0)->rest && expand(wanted)->form != KEYS)
        return " Parentheses make a set. Group expressions with '{ }'.";
    return "";
}

static Text name_of(Node *item) { return item->label ? item->label : item->parameter; }

// A handler can have a compatible result but fail with the wrong error.
static void check_needs(Place site, Text name, Node *given, Node *wanted) {
    if (given->form != ARROW || wanted->form != ARROW) return;
    each (i, given->needs) {
        Node *required = expand(given->needs.items[i]);
        each (j, wanted->needs) {
            Node *offered = expand(wanted->needs.items[j]);
            if (!required->binding || required->binding != offered->binding ||
                fits(structure(offered), structure(required)))
                continue;
            if (atom(required, "#Fail") && required->arguments.len == 1) {
                Node *why = required->arguments.items[0];
                if (why->form == CHOICE) why = unite(part(why, 0), part(why, 1));
                error(
                    site, "4.5",
                    "%s needs #Fail[%s], but it is called with %s. Handle the other failures in the function with 'catch'.",
                    name, describe(why), describe(offered));
            }
            error(site, "4.5", "%s needs %s, but it is called with %s.", name, describe(required), describe(offered));
        }
    }
}

_Noreturn void bad_argument(Module *here, Node *site, int number, Node *formal, Node *wanted, Node *given) {
    Text parameter = name_of(formal);
    Text name = parameter ? fmt("'%s'", parameter) : fmt("Argument %d", number);
    check_needs(at(site), name, expand(given), expand(wanted));
    if (wanted->form == ARROW && formal->form == ARROW) {
        wanted = copy_node(wanted);
        wanted->needs = formal->needs;
    }
    Text need = describe(wanted), actual = describe(given);
    if (same(need, actual)) {
        need = qualified(wanted, here);
        actual = qualified(given, here);
    }
    Text hint = group_hint(given, wanted);
    if (atom(wanted, "Never"))
        hint = " No value has type Never. If a type argument cannot be inferred, write it explicitly.";
    error(at(site), "4.5", "%s must be %s, but it is %s.%s", name, need, actual, hint);
}

// Reuse the same placement as the type checker. With a spread there
// need not be a unique source expression for a particular position.
_Noreturn void bad_call(Module *here, Node *site, Node *fn, Node *args, Substitution sub, int mismatch) {
    Node *input = part(fn, 0), *keys = site->form == CALL ? part(site, 1) : NULL;
    Text hint = "";
    if (keys && keys->parts.len == args->parts.len) {
        int *dest = destinations(input, (Names) {0}, args);
        bool extra = false, position = false;
        each (i, args->parts) {
            Node *source = part(keys, i), *given = part(args, i);
            if (source->rest != SINGLE) continue;
            int n = dest[i];
            if (n < 0) {
                extra = true;
                if (!source->label)
                    position = true;
                else
                    hint = fmt(" There is no parameter named '%s'.", source->label);
            } else if (n == mismatch) {
                Node *formal = part(input, n);
                Node *wanted = substitute(formal, sub);
                if (fits(given, wanted)) continue;
                if (formal->arguments.len && !overlaps(formal, given)) wanted = formal;
                bad_argument(here, source, i + 1, formal, wanted, given);
            }
        }
        each (i, input->parts) {
            Node *formal = part(input, i);
            if (formal->rest != SINGLE || formal->fallback) continue;
            bool present = false;
            each (j, args->parts)
                if (dest[j] == i) present = true;
            if (present) continue;
            Text name = name_of(formal);
            if (position && formal->label)
                hint = fmt(" The parameter '%s' has a label, so write '%s = ...'.", name, name);
            else if (name && !*hint)
                hint = fmt(" '%s' has no argument.", name);
            else if (!*hint)
                hint = fmt(" Argument %d is missing.", i + 1);
            break;
        }
        if (extra && !*hint) hint = " There are more arguments than parameters.";
    }
    error(at(site), "4.5", "The argument is %s, but the function is %s.%s", describe(args), describe(fn), hint);
}

_Noreturn void bad_pattern(Node *pattern, Node *input, Node *given) {
    Text name = pattern->binding->name;
    int *dest = destinations(input, (Names) {0}, given);
    Text labels = NULL;
    each (i, given->parts) {
        Text label = part(given, i)->label;
        if (label) labels = labels ? fmt("%s, '%s'", labels, label) : fmt("'%s'", label);
    }
    each (i, pattern->parts) {
        Node *item = part(pattern, i);
        if (item->label && !key(given, -1, item->label))
            error(at(item), "4.8", "'%s' has no member '%s'.%s", name, item->label,
                  labels ? fmt(" It has %s.", labels) : "");
    }
    each (i, given->parts)
        if (dest[i] < 0 && part(given, i)->label) {
            Text label = part(given, i)->label;
            if (pattern->parts.len)
                error(at(pattern), "4.8", "The member '%s' of '%s' has a label, so write '%s' or '%s = ...'.", label,
                      name, label, label);
            error(at(pattern), "4.8", "The pattern leaves out '%s' of '%s'. Write '..' for the remaining members.",
                  label, name);
        }
    error(at(pattern), "4.8", "These keys do not match '%s'.", name);
}

_Noreturn void unreachable(Node *pattern, Node *test) {
    if (pattern->binding && pattern->binding->constructor) {
        Node *def = part(pattern->binding, 0);
        each (i, def->parts) {
            Node *item = part(def, i);
            if (!item->rest && item->label && !item->fallback && empty_type(item))
                error(at(pattern), "4.7",
                      "This branch is unreachable. '%s' has no values because its '%s' has the empty type %s.",
                      pattern->binding->name, item->label, describe(item));
        }
    }
    error(at(pattern), "4.7", "This branch is unreachable. No remaining input matches %s.", describe(test));
}

// A service's operations belong to the provided value. Find them in the
// module's public types, in the same order as their declarations.
_Noreturn void missing_export(Node *site, Text alias, Module *m, Text name) {
    Place place = at(site);
    if (site->form == GET && place.column > 1) --place.column;
    Text hint = "", first = NULL, all = NULL;
    each (i, m->scope.bindings) {
        Node *def = m->scope.bindings.items[i];
        if (!def->constructor || index_of(m->exports, def->name) < 0) continue;
        Node *item = key(part(def, 0), -1, name);
        if (!item || (item->form != ARROW && item->form != BOTH)) continue;
        if (!first) first = def->name;
        all = all ? fmt("%s and of '%s'", all, def->name) : fmt("'%s'", def->name);
    }
    if (first)
        hint = fmt(" It is a function of %s. Name the service in the function that uses it, as in '<- (%s : %s)'.", all,
                   alias, first);
    error(place, "3.14", "The module '%s' does not export '%s'.%s", alias, name, hint);
}
