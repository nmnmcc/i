// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"

// Each expression has one type. Needs accumulate in the innermost function or provision.
typedef struct Context {
    Program *p;
    Module *module;
    Nodes needs;
    struct Context *outer;
    Node *input;
    bool estimating;
} Context;

static bool has_parameter(Node *t);
static Node *infer(Context *c, Node *x, Node *expected);
static Node *binding(Context *c, Node *x);
static Node *function(Context *c, Node *x, Node *expected, bool signature);

static Node *unit(void) { return type_of(KEYS, NULL); }

static void require(Node *site, Node *actual, Node *expected, Text rule) {
    if (!fits(actual, expected))
        error(at(site), rule, "Expected %s, found %s.%s", describe(expected), describe(actual),
              group_hint(actual, expected));
}

static Node *reference(Node *definition) {
    Node *type = named(definition->name);
    type->binding = definition;
    type->token = definition->token;
    return type;
}

static Node *arrow(Node *input, Node *result) { return binary(ARROW, (Token) {.text = "->"}, input, result); }

static void need(Context *c, Node *service) {
    if (!service) return;
    if (service->rest == POSITIONS) {
        if (service->form == KEYS) {
            each (i, service->parts) need(c, part(service, i));
            return;
        }
        if (atom(service, "Never")) return;
        each (i, c->needs)
            if (same(c->needs.items[i]->name, service->name)) return;
        push(c->needs, service);
        return;
    }
    service = expand(service);
    if (!service || !service->binding) return;
    if (atom(service, "#Fail") && service->arguments.len && empty_type(service->arguments.items[0])) return;
    each (i, c->needs) {
        Node *other = c->needs.items[i];
        if (other->binding == service->binding) {
            if (atom(other, "#Fail") && other->arguments.len && service->arguments.len) {
                Node *result = reference(other->binding);
                Node *errors = unite(other->arguments.items[0], service->arguments.items[0]);
                push(result->arguments, errors);
                c->needs.items[i] = result;
            } else if (!overlaps(other, service)) {
                error(at(service), "4.6", "The needs %s and %s contradict each other.", describe(other),
                      describe(service));
            }
            return;
        }
    }
    int pos = c->needs.len;
    push(c->needs, service);
    while (pos > 0) {
        Node *other = c->needs.items[pos - 1];
        if (other->rest == SINGLE && strcmp(other->binding->name, service->binding->name) <= 0) break;
        c->needs.items[pos--] = other;
    }
    c->needs.items[pos] = service;
}

// A parameter that takes the rest of a callback's needs excludes each
// service already handled by that callback. The exclusion follows the
// parameter to its other occurrences in the same enclosing function.
typedef struct Study {
    Node *def;
    int sign;
    struct Study *previous;
} Study;

static void exclusions(Node *t, Text name, int sign, Study *seen, Nodes *found) {
    if (!t) return;
    Study visit;
    if (t->form == NAMED && t->binding) {
        if (!need_parameter(t, name)) return;
        for (Study *p = seen; p; p = p->previous)
            if (p->def == t->binding && p->sign == sign) return;
        visit = (Study) {t->binding, sign, seen};
        seen = &visit;
        t = structure(t);
    }
    if (t->form == ARROW) {
        if (index_of(t->parameters, name) >= 0) return;
        if (!sign) sign = 1;
        bool rest = false;
        each (i, t->needs) {
            Node *item = t->needs.items[i];
            if (item->rest == POSITIONS && same(item->name, name))
                rest = true;
            else
                exclusions(item, name, -sign, seen, found);
        }
        if (sign > 0 && rest)
            each (i, t->needs) {
                Node *service = t->needs.items[i]->binding;
                if (service) push(*found, service);
            }
        exclusions(part(t, 0), name, -sign, seen, found);
        exclusions(part(t, 1), name, sign, seen, found);
    } else {
        each (i, t->parts) exclusions(part(t, i), name, sign, seen, found);
        each (i, t->arguments) exclusions(t->arguments.items[i], name, sign, seen, found);
    }
}

static bool absent(Context *c, Text name, Node *definition) {
    for (; c; c = c->outer) {
        Nodes forbidden = {0};
        exclusions(c->input, name, 0, NULL, &forbidden);
        each (i, forbidden)
            if (forbidden.items[i] == definition) return true;
    }
    return false;
}

static void check_exclusions(Context *c, Node *site, Node *input, Substitution sub) {
    each (i, sub.arguments) {
        Node *given = sub.arguments.items[i];
        if (!given || given->form != KEYS || !given->parts.len) continue;
        Text name = sub.parameters.items[i];
        Nodes forbidden = {0};
        exclusions(input, name, 0, NULL, &forbidden);
        each (k, forbidden) {
            Node *service = forbidden.items[k];
            each (n, given->parts) {
                Node *arg = part(given, n);
                if (arg->binding == service || (arg->rest == POSITIONS && !absent(c, arg->name, service)))
                    error(at(site), "4.6", "'%s' must exclude %s.", name, service->name);
            }
        }
    }
}

static Node *member(Node *site, Node *t, int pos, Text label, bool strict) {
    t = expand(t);
    if (!t || atom(t, "?") || atom(t, "Never")) return NULL;
    if (t->form == CHOICE || t->form == BOTH) {
        bool required = strict && t->form == CHOICE;
        Node *left = member(site, part(t, 0), pos, label, required);
        Node *right = member(site, part(t, 1), pos, label, required);
        if (left || right) return unite(left, right);
    } else if (t->form == EXCEPT)
        return member(site, part(t, 0), pos, label, strict);
    else {
        Node *item = key(t, pos, label);
        if (item) return field(item, NULL, SINGLE);
    }
    if (strict) error(at(site), "4.13", "%s has no key '%s'.", describe(t), label ? label : fmt("%d", pos));
    return NULL;
}

static void visible(Context *c, Node *site, Node *type) {
    Node *t = expand(type);
    if (!t) return;
    if (t->form == CHOICE || t->form == BOTH || t->form == EXCEPT) {
        visible(c, site, part(t, 0));
        if (t->form != EXCEPT) visible(c, site, part(t, 1));
    } else if (t->binding && t->binding->constructor) {
        Node *d = t->binding;
        if (d->module != c->module && d->module != c->p->foundation && index_of(d->module->open, d->name) < 0)
            error(at(site), "3.14", "The keys of '%s' are private.", d->name);
    }
}

static void add_field(Node *set, Node *item) {
    if (item->label)
        each (i, set->parts) {
            if (same(part(set, i)->label, item->label)) {
                part(set, i) = item;
                return;
            }
        }
    if (item->rest != SINGLE)
        each (i, set->parts) {
            if (part(set, i)->rest == item->rest) {
                part(set, i) = field(unite(part(set, i), item), NULL, item->rest);
                return;
            }
        }
    // Keep positions before the labelled items, and the remaining labels
    // last. The value of an explicit label can be replaced by a later spread.
    int end = set->parts.len;
    push(set->parts, item);
    if (item->rest == LABELS || item->rest == OTHERS) return;
    while (end) {
        Node *prev = part(set, end - 1);
        if (prev->rest != LABELS && prev->rest != OTHERS && (item->label || !prev->label)) break;
        part(set, end) = prev;
        --end;
    }
    part(set, end) = item;
}

// Each alternative of a spread contributes a complete row [4.13]. A
// single open row would lose both the known keys and their correlation.
static Node *append_item(Node *set, Node *item, Node *value) {
    if (set->form == CHOICE) {
        Node *left = append_item(part(set, 0), item, value);
        Node *right = append_item(part(set, 1), item, value);
        return unite(left, right);
    }
    bool open = false;
    each (i, set->parts) {
        Rest rest = part(set, i)->rest;
        if (rest == POSITIONS || rest == OTHERS) open = true;
    }
    if (item->rest == SINGLE) {
        add_field(set, field(value, item->label, open && !item->label ? POSITIONS : SINGLE));
        return set;
    }
    Node *source = structure(value);
    if (source->form == CHOICE) {
        Node *second = unit();
        each (k, set->parts) push(second->parts, part(set, k));
        Node *left = append_item(set, item, part(source, 0));
        Node *right = append_item(second, item, part(source, 1));
        return unite(left, right);
    }
    if (source->form == EXCEPT) return append_item(set, item, part(source, 0));
    if (source->form == BOTH) {
        Node *a = part(source, 0), *b = part(source, 1);
        Node *common = intersect_type(a, b);
        if (common->form != BOTH) return append_item(set, item, common);
        // An unknown type parameter can restrict a row without adding
        // any known keys. The other constraint still describes a set.
        if (unknown(expand(a)) || atom(expand(a), "Data")) return append_item(set, item, b);
        if (unknown(expand(b)) || atom(expand(b), "Data")) return append_item(set, item, a);
    }
    if (atom(source, "Array")) {
        add_field(set, field(source->arguments.items[0], NULL, POSITIONS));
    } else if (source->form == KEYS) {
        each (k, source->parts) {
            Node *element = part(source, k);
            if (element->rest == LABELS || element->rest == OTHERS)
                each (j, set->parts) {
                    Node *previous = part(set, j);
                    if (!previous->label || key(source, -1, previous->label)) continue;
                    Node *later = element->rest == OTHERS ? named("Any") : element;
                    part(set, j) = field(unite(previous, later), previous->label, SINGLE);
                }
            if (element->rest == POSITIONS || element->rest == OTHERS) open = true;
            if (open && !element->label && element->rest == SINGLE) element = field(element, NULL, POSITIONS);
            add_field(set, element);
        }
    } else if (atom(source, "?"))
        add_field(set, field(named("Any"), NULL, OTHERS));
    else
        error(at(item), "4.13", "Cannot spread %s.", describe(value));
    return set;
}

static Node *set_type(Context *c, Node *x, Node *expected) {
    Node *result = unit();
    int pos = 0;
    each (i, x->parts) {
        Node *item = part(x, i);
        Node *wanted = member(item, expected, pos, item->label, false);
        Node *v = infer(c, item, wanted);
        if (item->rest != SINGLE) visible(c, item, v);
        result = append_item(result, item, v);
        if (!item->label) {
            if (item->rest == SINGLE)
                pos++;
            else if (result->form == KEYS) {
                pos = 0;
                each (k, result->parts)
                    if (!part(result, k)->label && !part(result, k)->rest) ++pos;
            }
        }
    }
    return result;
}

// The needs not supplied by a parameter belong to its spread [4.6].
static void receive_needs(Substitution sub, Nodes places, Nodes given) {
    each (i, places) {
        Node *place = places.items[i];
        if (place->rest != POSITIONS || place->binding) continue;
        int index = index_of(sub.parameters, place->name);
        if (index < 0) continue;
        Node *before = sub.arguments.items[index];
        if (before && before->form != KEYS) continue;
        Context row = {0};
        if (before)
            each (j, before->parts) need(&row, part(before, j));
        each (j, given) {
            Node *service = expand(given.items[j]);
            bool supplied = false;
            each (k, places) {
                Node *p = expand(places.items[k]);
                if (p->binding && p->binding == service->binding) supplied = true;
            }
            if (!supplied) need(&row, service);
        }
        Node *all = unit();
        all->row = true;
        all->parts = row.needs;
        sub.arguments.items[index] = all;
    }
}

static Substitution solve(Names parameters, Nodes explicit, Nodes params, Nodes args);
static Node *domain(Node *fn);

// Recursion through aliases can revisit the same two types. A second
// visit would deliver exactly the same constraints [4.10].
typedef struct Receipt {
    Node *param, *arg;
    struct Receipt *previous;
} Receipt;

static void receive(Substitution sub, Node *param, Node *arg, Receipt *seen) {
    if (!param || !arg) return;
    Receipt here = {param, arg, seen};
    if ((param->form == NAMED && param->binding) || (arg->form == NAMED && arg->binding)) {
        for (Receipt *p = seen; p; p = p->previous)
            if (equal_type(param, p->param) && equal_type(arg, p->arg)) return;
        seen = &here;
    }
    if (param->form == NAMED && !param->binding) {
        int n = index_of(sub.parameters, param->name);
        if (n >= 0) {
            sub.arguments.items[n] = unite(sub.arguments.items[n], arg);
            return;
        }
    }
    if (arg->form == NAMED && arg->binding && !arg->binding->constructor && !same(param->name, arg->name)) {
        receive(sub, param, expand(arg), seen);
        return;
    }
    if (param->form == BOTH || param->form == EXCEPT) {
        receive(sub, part(param, 0), arg, seen);
        return;
    }
    if (arg->form == BOTH && param->form == ARROW) {
        Node *wanted = substitute(part(param, 0), sub);
        bool left = overlaps(wanted, domain(part(arg, 0))), right = overlaps(wanted, domain(part(arg, 1)));
        if (left || !right) receive(sub, param, part(arg, 0), seen);
        if (right || !left) receive(sub, param, part(arg, 1), seen);
        return;
    }
    if (arg->form == CHOICE) {
        each (i, arg->parts) receive(sub, param, part(arg, i), seen);
        return;
    }
    if (param->form == CHOICE) {
        each (i, param->parts)
            if (!unknown(arg) && !unknown(part(param, i)) && overlaps(arg, part(param, i))) {
                receive(sub, part(param, i), arg, seen);
                return;
            }
        Node *free = NULL;
        each (i, param->parts)
            if (unknown(part(param, i)) && index_of(sub.parameters, part(param, i)->name) >= 0) {
                if (free)
                    error(at(param), "4.10", "Both '%s' and '%s' can receive this argument.", free->name,
                          part(param, i)->name);
                free = part(param, i);
            }
        if (free) receive(sub, free, arg, seen);
        return;
    }
    if (param->form == NAMED && (arg->form == NAMED || (arg->form == KEYS && arg->binding)) &&
        (same(param->name, arg->name) || (param->binding && param->binding == arg->binding)) &&
        param->arguments.len == arg->arguments.len) {
        each (i, param->arguments) receive(sub, param->arguments.items[i], arg->arguments.items[i], seen);
    } else if (param->form == NAMED && param->binding && !param->binding->constructor)
        receive(sub, expand(param), arg, seen);
    else if (param->form == KEYS && arg->form == KEYS) {
        if (param->row || arg->row) {
            receive_needs(sub, param->parts, arg->parts);
            return;
        }
        int pos = 0;
        each (i, param->parts) {
            Node *item = part(param, i);
            receive(sub, item, key(arg, pos, item->label), seen);
            if (!item->label) pos++;
        }
    } else if (param->form == ARROW && arg->form == ARROW) {
        Node *input = part(param, 0);
        if (arg->parameters.len) {
            Node *specialized = instantiate(arg, substitute(input, sub));
            if (specialized) arg = specialized;
        }
        each (k, input->parts) {
            Node *item = part(input, k);
            int n = index_of(sub.parameters, item->name);
            if (item->form != NAMED || n < 0 || !sub.arguments.items[n]) {
                Node *given = key(part(arg, 0), k, item->label);
                if (given && !atom(given, "?")) receive(sub, item, given, seen);
            }
        }
        receive(sub, part(param, 1), part(arg, 1), seen);
        receive_needs(sub, param->needs, arg->needs);
        each (i, param->needs) {
            Node *wanted = param->needs.items[i];
            if (wanted->rest != SINGLE) continue;
            bool supplied = false;
            each (k, arg->needs) {
                Node *actual = arg->needs.items[k];
                if (wanted->binding == actual->binding) {
                    receive(sub, wanted, actual, seen);
                    supplied = true;
                }
            }
            // A callback that never fails fixes its failure parameter at
            // Never before the next callback receives its input (4.10).
            if (!supplied && atom(wanted, "#Fail") && wanted->arguments.len)
                receive(sub, wanted->arguments.items[0], named("Never"), seen);
        }
    }
}

// A parameter used for both reading and writing in callbacks describes state [4.10].
// An initial literal by itself does not constrain subsequent writes to that one value.
static int variance(Node *type, Text name, int direction) {
    if (!type) return 0;
    if (atom(type, name) && !type->binding) return direction;
    int mask = 0;
    each (i, type->parts) mask |= variance(part(type, i), name, type->form == ARROW && !i ? 3 - direction : direction);
    each (i, type->arguments) mask |= variance(type->arguments.items[i], name, direction);
    return mask;
}

static bool state(Nodes parameters, Text name) {
    int mask = 0;
    each (i, parameters) {
        Node *type = parameters.items[i];
        if (type->form == ARROW) mask |= variance(type, name, 1);
    }
    return mask == 3;
}

static Substitution solve(Names parameters, Nodes explicit, Nodes params, Nodes args) {
    Substitution sub = {.parameters = parameters};
    each (i, parameters) push(sub.arguments, NULL);
    each (i, params) receive(sub, params.items[i], args.items[i], NULL);
    // The output from one branch can make another branch applicable.
    // A branch contributes its full output the first time it applies.
    each (i, params) {
        Node *param = params.items[i], *arg = args.items[i];
        if (!arg || param->form != ARROW || arg->form != BOTH) continue;
        for (int n = 0; n < 2 * parameters.len + 2; n++) {
            Node *before = substitute(part(param, 0), sub);
            receive(sub, param, arg, NULL);
            if (fits(substitute(part(param, 0), sub), before)) break;
        }
    }
    each (i, parameters) {
        Node *t = sub.arguments.items[i];
        Text name = parameters.items[i];
        if (t && t->form == LITERAL && state(params, name))
            each (j, params) {
                Node *p = params.items[j], *a = args.items[j];
                if (!a || p->form != ARROW || a->form != ARROW) continue;
                Node *input = part(p, 0);
                each (k, input->parts) {
                    Node *item = part(input, k), *bound = key(part(a, 0), k, item->label);
                    if (atom(item, name) && bound && !unknown(bound) && fits(base(t), bound))
                        sub.arguments.items[i] = base(t);
                }
            }
        if (i < explicit.len && explicit.items[i]) sub.arguments.items[i] = explicit.items[i];
        if (!sub.arguments.items[i]) sub.arguments.items[i] = named("Never");
    }
    return sub;
}

// The parameters of the requested function describe one call to the
// generic function. Use that call to determine its type arguments [4.5].
Node *instantiate(Node *fn, Node *input) {
    bool ok;
    Nodes placed = place(part(fn, 0), input, &ok);
    if (!ok) return NULL;
    Substitution sub = solve(fn->parameters, (Nodes) {0}, part(fn, 0)->parts, placed);
    Node *result = copy_node(substitute(fn, sub));
    result->parameters = (Names) {0};
    return result;
}

static Node *domain(Node *fn) {
    fn = expand(fn);
    if (fn->form == ARROW) return part(fn, 0);
    if (fn->form != BOTH) return named("Never");
    return binary(CHOICE, fn->token, domain(part(fn, 0)), domain(part(fn, 1)));
}

static Node *branches(Context *c, Node *fn, Node *args) {
    fn = expand(fn);
    if (fn->form == BOTH) {
        Node *left = branches(c, part(fn, 0), args);
        Node *right = branches(c, part(fn, 1), args);
        return unite(left, right);
    }
    if (fn->form != ARROW || !overlaps(args, part(fn, 0))) return NULL;
    each (i, fn->needs) need(c, fn->needs.items[i]);
    return part(fn, 1);
}

static Node *apply(Context *c, Node *site, Node *fn, Node *args, Nodes explicit, bool required) {
    if (args->form == CHOICE) {
        Node *left = apply(c, site, fn, part(args, 0), explicit, required);
        Node *right = apply(c, site, fn, part(args, 1), explicit, required);
        return unite(left, right);
    }
    fn = expand(fn);
    if (!fn || atom(fn, "?")) return named("?");
    if (atom(fn, "Never")) return fn;
    if (fn->form == BOTH || fn->form == CHOICE) {
        if (fn->form == CHOICE && required) {
            Node *a = apply(c, site, part(fn, 0), args, explicit, true);
            Node *b = apply(c, site, part(fn, 1), args, explicit, true);
            return unite(a, b);
        }
        if (fn->form == BOTH && !explicit.len && !fn->parameters.len) {
            if (required) {
                Node *offered = accepted(fn, args);
                if (offered && !fits(args, offered))
                    error(at(site), "4.5", "No branch of %s handles %s.", describe(fn),
                          describe(without_type(args, offered)));
            }
            bool positional = true, variable = false;
            each (i, args->parts) {
                if (part(args, i)->label || part(args, i)->rest == LABELS) positional = false;
                if (part(args, i)->rest == POSITIONS) variable = true;
            }
            if (positional && variable && fits(args, domain(fn))) return branches(c, fn, args);
        }
        Node *left = apply(c, site, part(fn, 0), args, explicit, false);
        Node *right = apply(c, site, part(fn, 1), args, explicit, false);
        if (required && ((!left && !right) || (fn->form == CHOICE && (!left || !right))))
            error(at(site), "4.5", "No matching branch of %s for %s.", describe(fn), describe(args));
        return unite(left, right);
    }
    if (fn->form != ARROW) {
        if (!required) return NULL;
        error(at(site), "4.5", "%s is not a function.", describe(fn));
    }
    if (explicit.len && explicit.len != fn->parameters.len &&
        !(explicit.len + 1 == fn->parameters.len && same(fn->parameters.items[fn->parameters.len - 1], "N")))
        error(at(site), "4.10", "Expected %d type arguments, found %d.", fn->parameters.len, explicit.len);
    bool ok;
    Node *input = part(fn, 0);
    Nodes placed = place(input, args, &ok);
    Substitution sub = solve(fn->parameters, explicit, input->parts, placed);
    int mismatch = -1;
    if (ok && required) check_exclusions(c, site, input, sub);
    each (i, input->parts) {
        Node *arg = placed.items[i], *param = part(input, i);
        if (!arg || param->rest == OTHERS) continue;
        Node *wanted = substitute(param, sub);
        if (arg->form == ARROW && wanted->form == ARROW && arg->parameters.len) {
            Node *specialized = instantiate(arg, part(wanted, 0));
            if (specialized) placed.items[i] = arg = specialized;
        }
        if (!fits(arg, wanted) && (required || !overlaps(arg, wanted))) {
            if (ok) mismatch = i;
            ok = false;
        }
    }
    if (!ok) {
        if (!required) return NULL;
        bad_call(c->module, site, fn, args, sub, mismatch);
    }
    for (int pass = 0; pass < 2; pass++)
        each (i, fn->needs) {
            Node *service = fn->needs.items[i];
            if ((service->rest != SINGLE) == pass) need(c, substitute(service, sub));
        }
    each (i, input->parts) {
        Node *param = part(input, i), *arg = placed.items[i];
        if (param->form != ARROW || !arg || arg->form != ARROW) continue;
        bool delayed = false;
        each (j, param->needs) {
            Node *service = param->needs.items[j];
            if (service->rest == POSITIONS && need_parameter(part(fn, 1), service->name)) delayed = true;
        }
        if (delayed) continue;
        each (k, arg->needs) {
            Node *needed = arg->needs.items[k];
            bool provided = false;
            each (j, param->needs)
                if (param->needs.items[j]->binding == needed->binding) provided = true;
            if (!provided) need(c, needed);
        }
    }
    Node *result = substitute(part(fn, 1), sub);
    return field(result, NULL, SINGLE);
}

// A set can hold several independently updated values. Widen a literal
// standing alone in such a field, preserving unions such as "red" | "green".
static Node *state_input(Node *t) {
    if (t->form == LITERAL) return field(base(t), t->label, t->rest);
    if (t->form == EXCEPT) return field(part(t, 0), t->label, t->rest);
    if (t->form != KEYS) return t;
    Node *copy = copy_node(t);
    copy->parts = (Nodes) {0};
    each (i, t->parts) push(copy->parts, state_input(part(t, i)));
    return copy;
}

static bool specified(Node *pattern) {
    if (pattern->form != KEYS) return pattern->annotation || pattern->form == LITERAL;
    each (i, pattern->parts)
        if (part(pattern, i)->rest != OTHERS && !specified(part(pattern, i))) return false;
    return true;
}

// A step can return a state that differs from its initial value. Infer
// on a copy before reporting unreachable patterns in the final check.
// Only a failed trial can make a lone literal stand for its base [4.10].
static Node *try_step(Context *c, Node *item, Node *input) {
    Diagnostic trial, *previous = report;
    report = &trial;
    if (setjmp(trial.leave)) {
        report = previous;
        return NULL;
    }
    Context inner = {.p = c->p, .module = c->module, .outer = c, .estimating = true};
    Node *answer = infer(&inner, copy_branch(item), arrow(input, named("?")));
    report = previous;
    return answer;
}

static Node *step_input(Context *c, Node *item, Node *param, Substitution sub, Nodes explicit) {
    bool *state = alloc(sub.parameters.len * sizeof(bool)), repeat = false;
    each (i, sub.parameters) {
        state[i] = sub.arguments.items[i] && (i >= explicit.len || !explicit.items[i]) &&
                   variance(param, sub.parameters.items[i], 1) == 3;
        repeat |= state[i];
    }
    Node *input = substitute(part(param, 0), sub);
    if (!repeat) return input;
    int half = sub.parameters.len + 2;
    for (int round = 0; round < 2 * half; round++) {
        Node *step = try_step(c, item, input);
        if (step) receive(sub, part(param, 1), part(step, 1), NULL);
        if (!step || round >= half)
            each (i, sub.parameters)
                if (state[i]) sub.arguments.items[i] = state_input(sub.arguments.items[i]);
        Node *next = substitute(part(param, 0), sub);
        if (fits(next, input)) return next;
        input = next;
    }
    error(at(item), "4.11", "The state keeps growing. Write the parameter type.");
}

// Infer data arguments before callbacks, regardless of their source order. A callback can
// determine the input of a later callback. This does not change the evaluation order.
static Node *arguments(Context *c, Node *fn, Node *keys, Nodes explicit) {
    if (!fn || fn->form != ARROW || !fn->parameters.len)
        return set_type(c, keys, fn && fn->form == ARROW ? part(fn, 0) : NULL);
    each (i, keys->parts)
        if (part(keys, i)->rest != SINGLE) return set_type(c, keys, part(fn, 0));
    Node *input = part(fn, 0), *args = unit();
    Substitution sub = {.parameters = fn->parameters};
    each (i, fn->parameters) push(sub.arguments, i < explicit.len ? explicit.items[i] : NULL);
    each (i, keys->parts) {
        Node *item = part(keys, i);
        push(args->parts, field(named("?"), item->label, SINGLE));
    }
    for (int round = 0; round < 2; round++) {
        int pos = 0;
        each (i, keys->parts) {
            Node *item = part(keys, i);
            Node *param = key(input, pos, item->label);
            if (!item->label) pos++;
            if (!param)
                each (j, input->parts) {
                    Node *one = part(input, j);
                    if (one->rest == (item->label ? LABELS : POSITIONS) ||
                        (item->label && same(item->label, one->parameter)))
                        param = one;
                }
            if ((item->form == FUNCTION) != (round == 1)) continue;
            if (round == 1 && param && param->form == ARROW) {
                each (k, sub.arguments) {
                    Node *known = sub.arguments.items[k];
                    int uses = variance(part(param, 0), sub.parameters.items[k], 1);
                    if (!known && !uses) sub.arguments.items[k] = named("Never");
                }
            }
            Node *expected = substitute(param, sub);
            if (expected && expected->form == ARROW && item->form == FUNCTION) {
                // Propagate input information independently of a result yet to be inferred.
                expected = arrow(part(expected, 0), named("?"));
                if (item->parts.len == 1) {
                    Node *patterns = part(part(item, 0), 0);
                    bool written = patterns->parts.len > 0;
                    each (k, patterns->parts) {
                        Node *p = part(patterns, k);
                        if (!specified(p)) written = false;
                        Node *type = key(part(param, 0), k, p->label);
                        if (type && type->form == NAMED && !type->binding && p->form == VAR && !p->annotation) {
                            int index = index_of(sub.parameters, type->name);
                            if (index >= 0 && !sub.arguments.items[index] && p->name[0] != '_') {
                                int *dest = destinations(input, (Names) {0}, args);
                                each (j, args->parts)
                                    if (dest[j] >= 0 && !atom(part(args, j), "?")) {
                                        Node *formal = part(input, dest[j]);
                                        if (!overlaps(formal, part(args, j)))
                                            bad_argument(c->module, part(keys, j), j + 1, formal, formal,
                                                         part(args, j));
                                    }
                                error(at(p), "4.9", "Cannot determine the type of '%s'.", p->name);
                            }
                        }
                    }
                    if (written) expected = NULL;
                }
                if (expected && param->form == ARROW) part(expected, 0) = step_input(c, item, param, sub, explicit);
            }
            Node *type = infer(c, item, expected);
            part(args, i) = field(type, item->label, SINGLE);
            if (param) receive(sub, param, type, NULL);
        }
    }
    return args;
}

Node *constructor_type(Node *def) {
    Node *body = part(def, 0), *result = reference(def);
    each (i, body->parameters) push(result->arguments, named(body->parameters.items[i]));
    each (i, def->parameters) push(result->arguments, named(def->parameters.items[i]));
    Node *input = copy_node(body);
    input->parameters = (Names) {0};
    Node *fn = arrow(input, result);
    fn->owner = def;
    fn->parameters = body->parameters;
    return fn;
}

static Node *alternative(Node *t, Node *constructor) {
    t = expand(t);
    if (!t || t->binding == constructor) return t;
    if (t->form == CHOICE) {
        Node *a = alternative(part(t, 0), constructor), *b = alternative(part(t, 1), constructor);
        return unite(a, b);
    }
    if (t->form == EXCEPT || t->form == BOTH) return alternative(part(t, 0), constructor);
    return NULL;
}

static bool has_parameter(Node *t) {
    if (!t) return false;
    if (t->form == CHOICE) return has_parameter(part(t, 0)) || has_parameter(part(t, 1));
    return unknown(t) && !atom(t, "?");
}

static bool function_part(Node *t, Names params, bool in_function) {
    if (in_function && t->form == NAMED && !t->binding && index_of(params, t->name) >= 0) return true;
    each (i, t->parts)
        if (function_part(part(t, i), params, in_function || t->form == ARROW)) return true;
    each (i, t->arguments)
        if (function_part(t->arguments.items[i], params, in_function)) return true;
    return false;
}

typedef struct Testing {
    Node *definition;
    struct Testing *previous;
} Testing;

static bool can_test(Node *t, Testing *seen) {
    Testing here;
    if (t->form == NAMED && t->binding && !t->binding->constructor) {
        for (Testing *p = seen; p; p = p->previous)
            if (p->definition == t->binding) return true;
        here = (Testing) {t->binding, seen};
        seen = &here;
        t = expand(t);
    }
    if (t->form == ARROW || atom(t, "Handle") || unknown(t)) return false;
    if (t->binding && t->binding->constructor && t->arguments.len) {
        Node *def = part(t->binding, 0);
        if (function_part(def, def->parameters, false)) return false;
    }
    each (i, t->parts)
        if (!can_test(part(t, i), seen)) return false;
    each (i, t->arguments)
        if (!can_test(t->arguments.items[i], seen)) return false;
    return true;
}

static bool testable(Node *t) { return can_test(t, NULL); }

static bool distinguishes(Node *input, Node *t) {
    Node *u = expand(input);
    if (u->form == CHOICE) return distinguishes(part(u, 0), t) && distinguishes(part(u, 1), t);
    if (unknown(t)) return same(t->name, u->name);
    return !overlaps(input, t) || fits(input, t);
}

static Node *pattern(Context *c, Node *pat, Node *expected, Names names, bool signature) {
    if (pat->form == LITERAL) return pat;
    if (pat->form == VAR) {
        Node *t = pat->annotation ? pat->annotation : expected;
        if (!t) t = named("?");
        if (!signature && expected && pat->annotation && !testable(t) && !distinguishes(expected, t))
            error(at(pat), "4.8", "Cannot distinguish %s from %s at run time.", describe(t), describe(expected));
        if (pat->fallback && !signature) {
            if (!pat->annotation || same(pat->name, "_")) error(at(pat), "4.16", "A default needs a name and type.");
            require(pat, infer(c, pat->fallback, t), t, "4.16");
        }
        if (pat->rest == POSITIONS || pat->rest == LABELS) {
            Node *rest = unit();
            push(rest->parts, field(t, NULL, pat->rest));
            pat->inferred = rest;
        } else
            pat->inferred = t;
        return t;
    }
    if (pat->form != KEYS) return named("?");
    Node *result = unit();
    int pos = 0;
    Node *given = pat->binding ? part(pat->binding, 0) : expected;
    if (pat->binding) {
        Node *input = unit();
        int n = 0;
        each (i, pat->parts) {
            Node *item = part(pat, i);
            if (item->rest == POSITIONS || item->rest == LABELS)
                error(at(item), "4.8", "A constructor pattern cannot bind the other keys.");
            Node *param = field(named("Any"), item->label, item->rest);
            if (!item->label && item->rest == SINGLE && n < names.len) param->parameter = names.items[n++];
            push(input->parts, param);
        }
        bool ok;
        place(input, given, &ok);
        if (!ok) bad_pattern(pat, input, given);
    }
    if (!pat->binding && expected && expand(expected)->form == EXCEPT) {
        Node *match = unit();
        each (i, pat->parts) {
            Node *x = part(pat, i), *type = x->form == LITERAL ? x : x->annotation;
            push(match->parts, field(type ? type : named("Any"), x->label, x->rest));
        }
        given = intersect_type(expected, match);
    }
    Node *whole = expand(expected);
    while (whole && whole->form == EXCEPT) whole = expand(part(whole, 0));
    if (pat->binding && expected) {
        Node *e = alternative(expected, pat->binding);
        if (e)
            given = structure(e);
        else if (atom(whole, "Any") || atom(whole, "Data")) {
            Substitution sub = {.parameters = given->parameters};
            each (i, given->parameters) push(sub.arguments, whole);
            given = substitute(given, sub);
        }
        if (expected->form == CHOICE && has_parameter(expected))
            each (i, pat->parts) {
                Node *item = part(pat, i);
                if (item->form == VAR && item->name[0] != '_')
                    error(at(item), "4.8", "Cannot inspect a type parameter.");
            }
    }
    each (i, pat->parts) {
        Node *item = part(pat, i);
        if (item->rest == OTHERS) {
            push(result->parts, field(named("Any"), NULL, OTHERS));
            continue;
        }
        Text name = !item->label && pos < names.len ? names.items[pos] : NULL;
        Node *from = name ? member(item, given, 0, name, false) : NULL;
        if (!from) from = member(item, given, pos, item->label, false);
        // When this pattern matches, the key is present. A rest item can
        // tell us its type even though direct access is not guaranteed.
        if (!from && given && given->form == KEYS)
            each (j, given->parts) {
                Node *rest = part(given, j);
                if (rest->rest == (item->label ? LABELS : POSITIONS)) from = field(rest, NULL, SINGLE);
                if (rest->rest == OTHERS) from = named("Any");
            }
        if (pat->binding && item->fallback) error(at(item), "4.16", "Constructor patterns cannot have defaults.");
        if (from && from->form == ARROW && atom(whole, "Any")) from = named("Any");
        if (atom(whole, "Data")) from = from ? intersect_type(from, named("Data")) : named("Data");
        if (!from && atom(whole, "Any")) from = named("Any");
        Node *type = pattern(c, item, from, position_names(item), signature);
        if ((item->rest == LABELS || item->rest == POSITIONS) && !item->annotation && given && given->form == KEYS) {
            Node *others = unit();
            int n = 0;
            each (k, given->parts) {
                Node *arg = part(given, k);
                if (arg->rest == item->rest)
                    push(others->parts, arg);
                else if (arg->rest != SINGLE)
                    continue;
                else if (arg->label && item->rest == LABELS && !key(pat, -1, arg->label))
                    push(others->parts, arg);
                else if (!arg->label && item->rest == POSITIONS && n++ >= pos)
                    push(others->parts, arg);
            }
            item->inferred = others;
        }
        Node *component = field(type, item->label, item->rest);
        component->fallback = item->fallback;
        if (!item->label && item->rest == SINGLE) {
            component->parameter = name;
            pos++;
        }
        push(result->parts, component);
    }
    if (pat->binding) {
        Node *ref = reference(pat->binding);
        Node *def = part(pat->binding, 0);
        Substitution sub = {.parameters = def->parameters};
        each (i, def->parameters) push(sub.arguments, NULL);
        int position = 0;
        each (i, result->parts) {
            Node *item = part(result, i);
            if (item->rest != SINGLE) continue;
            Node *source = item->parameter ? key(def, -1, item->parameter) : NULL;
            if (!source) source = key(def, position, item->label);
            if (!item->label) position++;
            if (source) receive(sub, source, field(item, NULL, SINGLE), NULL);
        }
        each (i, sub.arguments) {
            Node *type = sub.arguments.items[i];
            push(ref->arguments, type ? type : named("?"));
        }
        each (i, pat->binding->parameters) push(ref->arguments, named(pat->binding->parameters.items[i]));
        return ref;
    }
    return result;
}

static bool contains_unknown(Node *t) {
    if (!t || atom(t, "?")) return true;
    each (i, t->parts)
        if (contains_unknown(part(t, i))) return true;
    return false;
}

static void unused(Program *p, Node *pat) {
    if (pat->form == VAR && pat->name[0] != '_' && !pat->used && !pat->generated && !p->unused) p->unused = pat;
    each (i, pat->parts) unused(p, part(pat, i));
}

static Node *result_of(Node *fn, Context *all) {
    if (fn->form == ARROW) {
        each (i, fn->needs) need(all, fn->needs.items[i]);
        return part(fn, 1);
    }
    Node *a = result_of(part(fn, 0), all), *b = result_of(part(fn, 1), all);
    return unite(a, b);
}

// The members a pattern matches are independent of the values bound to
// its names. Keep a constructor on the row when a subpattern, such as
// #Branch(left = #Leaf(), ..), narrows one of its keys.
static Node *matches(Node *pat, Node *input) {
    if (pat->form == VAR) return pat->annotation ? pat->annotation : named("Any");
    if (pat->form == LITERAL) return pat;
    if (pat->binding && !pat->parts.len) return reference(pat->binding);
    Node *row = unit();
    row->binding = pat->binding;
    Node *given = pat->binding ? structure(alternative(input, pat->binding)) : input;
    if (pat->binding && !given) given = part(pat->binding, 0);
    Names names = position_names(pat);
    int pos = 0;
    each (i, pat->parts) {
        Node *item = part(pat, i);
        Text label = item->label;
        if (item->rest == OTHERS) {
            push(row->parts, field(named("Any"), NULL, OTHERS));
            continue;
        }
        if (!label && pos < names.len && names.items[pos] && member(item, given, -1, names.items[pos], false))
            label = names.items[pos];
        Node *from = member(item, given, pos, label, false);
        Node *part = field(matches(item, from), label, item->rest);
        part->fallback = item->fallback;
        push(row->parts, part);
        if (!item->label) ++pos;
    }
    return row;
}

static bool accepts_need(Nodes needs, Node *required) {
    each (i, needs)
        if (needs.items[i]->rest != SINGLE || needs.items[i]->binding == required->binding) return true;
    return false;
}

static bool signatures(Node *type, Nodes *list) {
    Node *t = expand(type);
    if (t->form == BOTH) return signatures(part(t, 0), list) && signatures(part(t, 1), list);
    if (t->form != ARROW) return false;
    push(*list, t);
    return true;
}

// Every promised input has to be covered. A source branch need only be
// reached by one such input. Reuse its checked copy for code generation,
// with a test of the domain when several copies can match the same row.
static void overload(Context *c, Node *x, Nodes types) {
    if (c->estimating || x->checked) return;
    Nodes lowered = {0};
    bool *reached = alloc(x->parts.len * sizeof(bool));
    each (i, types) {
        Node *type = types.items[i], *input = part(type, 0), *remaining = input;
        Node *one = copy_node(x);
        one->parts = (Nodes) {0};
        each (j, x->parts) {
            Node *branch = part(x, j), *keys = part(branch, 0);
            Node *accepts = matches(keys, input);
            if (!overlaps(remaining, accepts)) continue;
            reached[j] = true;
            Node *copy = copy_branch(branch);
            push(one->parts, copy);
            push(lowered, copy);
            if (!keys->guard) remaining = without_type(remaining, accepts);
        }
        if (!empty_type(remaining)) error(at(x), "4.7", "No branch handles %s.", describe(remaining));
        if (!one->parts.len) continue;
        Node *actual = function(c, one, type, false);
        require(x, actual, type, "4.12");
        if (i + 1 < types.len)
            each (j, one->parts) {
                Node *keys = part(part(one, j), 0);
                Node *accepted = matches(keys, input);
                for (int k = i + 1; k < types.len; k++) {
                    Node *other = part(types.items[k], 0);
                    if (overlaps(accepted, other) && !fits(other, input)) {
                        part(part(one, j), 0)->inferred = input;
                        break;
                    }
                }
            }
    }
    each (i, x->parts)
        if (!reached[i]) error(at(part(part(x, i), 0)), "4.7", "No input of the written type reaches this branch.");
    x->parts = lowered;
    x->checked = true;
}

static Node *function(Context *c, Node *x, Node *expected, bool signature) {
    Names names = position_names(x);
    Node *written = x->parameters.len ? NULL : expand(expected);
    if (written && written->form == BOTH) {
        Nodes types = {0};
        if (signatures(written, &types)) {
            if (!signature) overload(c, x, types);
            return expected;
        }
    }
    Node *input = written && written->form == ARROW ? part(written, 0) : NULL;
    Node *expected_result = input ? part(written, 1) : NULL;
    Node *result = NULL;
    Node *remaining = input && input->parts.len == 1 && part(input, 0)->rest == SINGLE ? part(input, 0) : NULL;
    if (remaining && unknown(remaining) && x->parts.len == 1) remaining = NULL;
    // Multi-argument branches remove a whole product. Subtracting each
    // component in isolation loses the relation between the keys.
    Node *rows = input && (input->parts.len != 1 || part(input, 0)->rest != SINGLE) ? input : NULL;
    if (rows)
        each (i, input->parts)
            if (part(input, i)->rest || part(input, i)->fallback) rows = NULL;
    each (i, x->parts) {
        Node *branch = part(x, i), *keys = part(branch, 0);
        Context inner = {.p = c->p, .module = c->module, .outer = c, .estimating = c->estimating};
        each (j, branch->needs) {
            Node *service = branch->needs.items[j];
            service->annotation = expand(service->annotation);
            service->inferred = service->annotation;
            if (!service->annotation->binding || !service->annotation->binding->constructor)
                error(at(service), "4.6", "A service must have a constructed type.");
            need(&inner, service->annotation);
            if (!signature) unused(c->p, service);
        }
        Node *available = rows ? rows : input;
        if (remaining && !atom(remaining, "Never")) {
            available = unit();
            push(available->parts, remaining);
        }
        Node *args = pattern(&inner, keys, available, names, signature);
        inner.input = args;
        if (rows && !signature) {
            Node *test = matches(keys, rows);
            if (!c->estimating && !overlaps(rows, test) && !empty_type(input)) unreachable(keys, test);
            if (!keys->guard) rows = without_type(rows, test);
        }
        parameter_kinds(args, x->parameters, at(branch));
        if (!signature && remaining && keys->parts.len == 1) {
            Node *item = part(keys, 0), *test = matches(item, remaining);
            if (item->annotation && item->annotation->form == ARROW && atom(remaining, "Any"))
                error(at(item), "4.8", "Cannot test a function signature at run time.");
            if (unknown(item->annotation) && item->annotation && atom(remaining, "Any"))
                error(at(item), "4.8", "Cannot test a type parameter at run time.");
            if (!c->estimating && !overlaps(remaining, test) && !empty_type(input)) unreachable(item, test);
            if (!keys->guard) remaining = without_type(remaining, test);
        }
        Node *want = branch->annotation ? branch->annotation : expected_result;
        Node *out = want ? want : named("Never");
        if (!signature) {
            if (input && x->binding && expected_result && !atom(expected_result, "?")) {
                each (k, input->parts) {
                    Node *item = part(input, k);
                    Node *actual = key(args, k, item->label);
                    if (item->parameter && (!actual || !same(item->parameter, actual->parameter)))
                        error(at(keys), "4.16", "The function has no position named '%s'.", item->parameter);
                    if (item->fallback && actual && !actual->fallback)
                        error(at(keys), "4.16", "A required parameter cannot be optional in its type.");
                }
            }
            if (!expected && x->binding && contains_unknown(args))
                error(at(keys), "4.9", "Cannot determine the parameter types of '%s'.", x->binding->name);
            if (keys->guard)
                require(keys->guard, infer(&inner, keys->guard, reference(lookup(&c->p->foundation->scope, "Bool"))),
                        reference(lookup(&c->p->foundation->scope, "Bool")), "4.7");
            Node *body = part(branch, 1);
            Node *actual = infer(&inner, body, want);
            if (want && !atom(want, "?"))
                require(body, actual, want, "4.12");
            else
                out = actual;
            unused(c->p, keys);
            if (written && written->form == ARROW && expected_result && !atom(expected_result, "?")) {
                each (k, inner.needs)
                    if (!accepts_need(written->needs, inner.needs.items[k]))
                        error(at(branch), "4.12", "The function type omits the need for %s.",
                              describe(inner.needs.items[k]));
            }
        }
        if (keys->guard && !signature && x->parts.len == 1 && !input)
            error(at(keys), "4.7", "The guard can leave an input unhandled.");
        Node *fn = arrow(args, out);
        fn->parameters = x->parameters;
        if (result && !input && !signature) {
            Node *earlier = branches(&inner, result, args);
            if (earlier) part(fn, 1) = unite(earlier, out);
            if (result->form == ARROW && overlaps(part(result, 0), args) && !testable(part(result, 0)) &&
                !distinguishes(args, part(result, 0)))
                error(at(keys), "4.8", "Cannot distinguish these function inputs at run time.");
        }
        fn->needs = inner.needs;
        if (!result)
            result = fn;
        else if (result->form == ARROW && fits(part(result, 0), args) && !contains_unknown(args)) {
            part(fn, 1) = unite(part(result, 1), out);
            each (k, result->needs) need(&inner, result->needs.items[k]);
            fn->needs = inner.needs;
            result = fn;
        } else
            result = binary(BOTH, x->token, result, fn);
    }
    if (result) result->parameters = x->parameters;
    if (input && !signature) {
        if (x->parts.len == 1 && result->form == ARROW && input->parts.len == part(result, 0)->parts.len) {
            each (j, input->parts) {
                Node *given = part(part(result, 0), j);
                if (!unknown(given) && !atom(given, "Never") &&
                    (part(part(part(x, 0), 0), j)->annotation || unknown(part(input, j)))) {
                    input = copy_node(input);
                    Nodes items = {0};
                    each (k, input->parts) push(items, k == j ? given : part(input, k));
                    input->parts = items;
                }
            }
        }
        if (rows && !empty_type(rows)) error(at(x), "4.7", "No branch handles %s.", describe(rows));
        if (remaining && !atom(remaining, "Never") && !unknown(remaining) && !empty_type(remaining)) {
            if (x->parts.len == 1 && !x->binding && part(part(x, 0), 0)->parts.len == 1 &&
                part(part(part(x, 0), 0), 0)->annotation && !overlaps(part(input, 0), remaining))
                error(at(x), "4.5", "The parameter cannot take %s.", describe(remaining));
            else
                error(at(x), "4.7", "No branch handles %s.", describe(remaining));
        }
        // A miss in every preceding branch leaves just the last
        // pattern. Keep this proof for lowering. Rechecking a recursive
        // annotation here could inspect a complete tree at every step.
        Node *last = part(part(x, x->parts.len - 1), 0);
        last->exhaustive = !c->estimating && !last->guard && (rows || (remaining && !unknown(remaining)));
        Context all = {.p = c->p, .module = c->module, .outer = c};
        Node *out = result_of(result, &all);
        result = arrow(input, out);
        result->parameters = x->parameters;
        result->needs = all.needs;
    }
    if (result) result->value = x;
    return result;
}

static Node *widen(Node *t) {
    if (t->form == CHOICE) return unite(widen(part(t, 0)), widen(part(t, 1)));
    return base(t);
}

static void widen_outputs(Node *t) {
    if (t->form == ARROW)
        part(t, 1) = widen(part(t, 1));
    else
        each (i, t->parts) widen_outputs(part(t, i));
}

static void estimate(Context *c, Group *group) {
    if (group->active || group->done) return;
    group->active = true;
    Nodes names = group->members;
    Context inner = {.p = c->p, .module = names.items[0]->module, .outer = c, .estimating = true};
    each (i, names) {
        Node *x = names.items[i];
        x->inferred = function(&inner, x->value, NULL, true);
    }
    // Every function sees the previous round's estimates, including its
    // own. In the second half of the rounds widen literal results [4.11].
    int half = names.len + 2;
    for (int round = 0;; round++) {
        if (round >= 2 * half)
            error(at(names.items[0]), "4.11", "The type of '%s' keeps growing. Write its result type.",
                  names.items[0]->name);
        Nodes next = {0};
        bool done = true;
        each (i, names) {
            Node *x = names.items[i], *t = function(&inner, x->value, NULL, false);
            if (round >= half) widen_outputs(t);
            if (!fits(t, x->inferred)) done = false;
            push(next, t);
        }
        each (i, names) names.items[i]->inferred = next.items[i];
        if (done) break;
    }
    group->active = false;
    group->done = true;
}

static Node *binding(Context *c, Node *x) {
    if (x->form == DEFINE) return constructor_type(x);
    if (x->group) estimate(c, x->group);
    if (x->inferred) return x->inferred;
    if (x->annotation) return x->annotation;
    if (!x->value) return named("?");
    if (x->checking) error(at(x), "3.11", "'%s' is used before it has a value.", x->name);
    x->checking = true;
    Context inner = {.p = c->p, .module = x->module, .outer = c, .estimating = c->estimating};
    if (x->value->form == FUNCTION) x->inferred = function(&inner, x->value, NULL, true);
    x->inferred = infer(&inner, x->value, NULL);
    x->checking = false;
    return x->inferred;
}

static Node *operator_type(Context *c, Node *x) {
    Node *a = infer(c, part(x, 0), NULL), *b = x->parts.len == 2 ? infer(c, part(x, 1), NULL) : NULL;
    Text op = x->name;
    if (same(op, "&&") || same(op, "||")) {
        require(part(x, 0), a, reference(lookup(&c->p->foundation->scope, "Bool")), "3.9");
        require(part(x, 1), b, reference(lookup(&c->p->foundation->scope, "Bool")), "3.9");
        return reference(lookup(&c->p->foundation->scope, "Bool"));
    }
    if (same(op, "==") || same(op, "!=")) {
        if (!overlaps(a, b) ||
            ((has_parameter(a) || !fits(a, named("Data"))) && (has_parameter(b) || !fits(b, named("Data")))))
            error(at(x), "4.15", "Cannot compare %s and %s.", describe(a), describe(b));
        Node *left = base(expand(a)), *right = base(expand(b));
        x->numeric = atom(left, "Int") && atom(right, "Int")       ? INT
                     : atom(left, "Float") && atom(right, "Float") ? FLOAT
                                                                   : SYMBOL;
        return reference(lookup(&c->p->foundation->scope, "Bool"));
    }
    if (same(op, "<>")) {
        require(x, a, named("String"), "4.5");
        require(x, b, named("String"), "4.5");
        return named("String");
    }
    bool ints = fits(a, named("Int")) && (!b || fits(b, named("Int")));
    bool floats = fits(a, named("Float")) && (!b || fits(b, named("Float")));
    if (!ints && !floats) error(at(x), "4.5", "Expected matching numeric operands for '%s'.", op);
    if (ints && floats && !c->estimating && !empty_type(a) && (!b || !empty_type(b)))
        error(at(x), "4.5", "Cannot determine the numeric type of '%s'.", op);
    x->numeric = ints ? INT : FLOAT;
    if (*op == '<' || *op == '>') return reference(lookup(&c->p->foundation->scope, "Bool"));
    if (ints && floats) return named("?");
    return named(ints ? "Int" : "Float");
}

// What C can pass instead of an 'I' for a type: INT, FLOAT, -1 for a Boolean, or 0 for nothing else.
static int plain_kind(Node *type) {
    Node *t = expand(type);
    if (t->form == LITERAL) return t->token.kind == INT || t->token.kind == FLOAT ? (int) t->token.kind : 0;
    if (t->form == NAMED && t->binding) return same(t->name, "#True") || same(t->name, "#False") ? -1 : 0;
    if (t->form == NAMED) return same(t->name, "Int") ? INT : same(t->name, "Float") ? FLOAT : 0;
    if (t->form == EXCEPT) return plain_kind(part(t, 0));
    if (t->form != CHOICE && t->form != BOTH) return 0;
    int first = plain_kind(part(t, 0)), second = plain_kind(part(t, 1));
    return first == second || (t->form == BOTH && first) ? first : t->form == BOTH ? second : 0;
}

// A function with plain values lends any other result, which has to be a part of an argument [6.2].
static void lends(Node *target) {
    Node *type = expand(target->annotation), *keys = part(type, 0);
    bool holds = plain_kind(part(type, 1));
    each (i, keys->parts) {
        Node *key = part(keys, i);
        holds |= key->rest != SINGLE || key->fallback || !plain_kind(key->annotation ? key->annotation : key);
    }
    if (!holds)
        error(at(target), "6.2",
              "A function with plain values lends its result, so it needs an argument that can have it.");
}

static void statement(Context *c, Node *s, bool top) {
    if (s->form == DEFINE) return;
    if (s->form == BIND) {
        Node *target = part(s, 0), *v = part(s, 1);
        Node *written = target->annotation;
        if (v->form == FOREIGN) {
            if (same(v->label, "plain")) lends(target);
            target->inferred = written;
            return;
        }
        if (target->group) estimate(c, target->group);
        if (target->form == VAR && v->form == FUNCTION && !written && !target->inferred)
            target->inferred = function(c, v, NULL, true);
        Node *type = infer(c, v, written);
        if (written) require(s, type, written, "4.12");
        pattern(c, target, written ? written : type, position_names(target), false);
        if (target->form != VAR && !c->estimating && !fits(type, matches(target, type)))
            error(at(target), "4.7", "The binding does not handle every value.");
        if (!top) unused(c->p, target);
    } else
        require(s, infer(c, s, NULL), unit(), "4.12");
}

static Node *infer(Context *c, Node *x, Node *expected) {
    Node *t = NULL;
    switch (x->form) {
    case FROZEN:
        t = x->annotation;
        each (i, x->needs) require(x->needs.items[i], infer(c, x->needs.items[i], t), t, "7.2");
        break;
    case LITERAL:
        t = x;
        break;
    case VAR:
    case GET:
        if (x->binding) {
            if (c->module != c->p->host && x->binding->module == c->p->foundation &&
                (same(x->name, "#Foreign") || same(x->name, "#Compiler")))
                error(at(x), "4.15", "The constructor '%s' is private.", x->name);
            t = binding(c, x->binding);
        } else {
            if (x->form == VAR) error(at(x), "3.10", "The name '%s' is not defined.", x->name);
            Node *receiver = infer(c, part(x, 0), NULL);
            visible(c, x, receiver);
            if (x->token.kind == INT && (x->name[0] == '-' || strtoull(x->name, NULL, 10) > INT32_MAX))
                error(at(x), "4.13", "%s has no key '%s'.", describe(receiver), x->name);
            t = member(x, receiver, x->token.kind == INT ? atoi(x->name) : -1, x->token.kind == INT ? NULL : x->name,
                       true);
        }
        break;
    case KEYS:
        t = set_type(c, x, expected);
        break;
    case FUNCTION:
        t = function(c, x, expected, false);
        break;
    case CALL: {
        Node *fn = part(x, 0), *args = part(x, 1);
        Node *callee = NULL;
        Nodes explicit = fn->arguments;
        fn->arguments = (Nodes) {0};
        if (fn->form != FUNCTION) {
            callee = infer(c, fn, NULL);
        }
        Node *actual = arguments(c, expand(callee), args, explicit);
        if (!callee) callee = infer(c, fn, arrow(actual, named("?")));
        fn->arguments = explicit;
        t = apply(c, x, callee, actual, explicit, true);
        break;
    }
    case OP:
        t = operator_type(c, x);
        break;
    case MACRO:
        if (same(x->name, "if")) {
            Node *args = part(x, 0);
            if (args->parts.len != 3) error(at(x), "7.1", "Expected three arguments to '@if'.");
            require(x, infer(c, part(args, 0), NULL), reference(lookup(&c->p->foundation->scope, "Bool")), "4.5");
            Node *yes = infer(c, part(args, 1), expected), *no = infer(c, part(args, 2), expected);
            t = unite(yes, no);
        }
        break;
    case BLOCK:
        for (int k = 0; k < x->parts.len - 1; k++) statement(c, part(x, k), false);
        t = infer(c, part(x, x->parts.len - 1), expected);
        break;
    case PROVIDE: {
        Node *services = expand(infer(c, part(x, 1), NULL));
        if (services->form != KEYS && !(c->estimating && unknown(services)))
            error(at(x), "4.14", "Expected a positional set of services.");
        // An alias does not introduce a new service. Resolve it before
        // checking uniqueness and subtracting the provided needs.
        Node *resolved = unit();
        each (i, services->parts) {
            Node *item = expand(part(services, i));
            if (part(services, i)->label || part(services, i)->rest != SINGLE ||
                (!(c->estimating && unknown(item)) && (!item->binding || !item->binding->constructor)))
                error(at(x), "4.14", "Expected a fixed positional set of constructed services.");
            push(resolved->parts, item);
            for (int j = 0; j < i; j++)
                if (item->binding && item->binding == part(resolved, j)->binding)
                    error(at(x), "4.14", "Repeated service '%s'.", item->name);
        }
        services = resolved;
        Context inner = {.p = c->p, .module = c->module, .outer = c, .estimating = c->estimating};
        t = infer(&inner, part(x, 0), expected);
        each (i, services->parts) {
            Node *given = part(services, i);
            if (!given->binding) continue;
            bool found = false, open = false;
            each (k, inner.needs) {
                Node *wanted = inner.needs.items[k];
                if (given->binding == wanted->binding) {
                    found = true;
                    if (!fits(structure(given), structure(wanted)))
                        error(at(x), "4.14", "The provided %s does not satisfy %s.", describe(given), describe(wanted));
                }
                if (wanted->rest == POSITIONS && !absent(c, wanted->name, given->binding)) open = true;
            }
            if (open && (!found || given->arguments.len))
                error(at(x), "4.14", "The remaining needs may include another %s.", given->name);
        }
        each (i, inner.needs)
            if (!accepts_need(services->parts, inner.needs.items[i])) need(c, inner.needs.items[i]);
        break;
    }
    case QUOTE:
        t = reference(lookup(&c->p->foundation->scope, "#Syntax"));
        break;
    default:
        break;
    }
    if (t && x->arguments.len) {
        Node *fn = expand(t);
        if (fn->parameters.len != x->arguments.len)
            error(at(x), "4.10", "Expected %d type arguments.", fn->parameters.len);
        t = substitute(fn, (Substitution) {fn->parameters, x->arguments});
        t->parameters = (Names) {0};
        each (i, x->arguments)
            if (!x->arguments.items[i]) push(t->parameters, fn->parameters.items[i]);
    }
    return x->inferred = t ? t : named("?");
}

// The signatures of host.run and testing.case define the services that
// they provide. Compare definitions, not spellings from another module.
static void services(Node *target, Node *fn, Module *m, Text name, int index, Text rule) {
    Node *provider = m ? lookup(&m->scope, name) : NULL;
    if (!provider || !provider->value || provider->value->form != FUNCTION)
        error(at(target), rule, "Missing service provider '%s'.", name);
    Node *input = part(part(provider->value, 0), 0);
    Node *body = index < input->parts.len ? expand(part(input, index)->annotation) : NULL;
    if (!body || body->form != ARROW) error(at(provider), rule, "Invalid provider '%s'.", name);
    each (i, fn->needs) {
        Node *service = fn->needs.items[i];
        bool provided = false;
        each (k, body->needs)
            if (service->binding && body->needs.items[k]->binding == service->binding) provided = true;
        if (!provided) error(at(target), rule, "'%s' cannot need %s.", target->name, describe(service));
    }
}

static void entry(Program *p) {
    Node *main = p->main ? lookup(&p->main->scope, "main") : NULL;
    if (!main) return;
    Node *fn = expand(main->inferred);
    if (!fn || fn->form != ARROW || part(fn, 0)->parts.len)
        error(at(main), "5.1", "'main' must be a function without parameters.");
    Node *result = part(fn, 1);
    if (!fits(result, binary(CHOICE, (Token) {0}, unit(), named("Int"))))
        error(at(main), "5.1", "'main' must return () or Int, found %s.", describe(result));
    services(main, fn, p->host, "run", 0, "5.1");
}

static void top_level(Program *p, Module *m, Node *s) {
    Context c = {.p = p, .module = m};
    statement(&c, s, true);
    if (c.needs.len) error(at(s), "4.14", "A top-level binding cannot need %s.", describe(c.needs.items[0]));
}

// A macro runs before the rest of the project has been checked. Check the
// bodies it will execute, including functions with a written signature and
// the host that supplies the compile-time services.
void check_expansion(Program *p) {
    each (i, p->order) {
        Module *m = p->order.items[i];
        if (!m->resolved) continue;
        each (j, m->body->parts) {
            Node *s = part(m->body, j);
            if (s->form == BIND && (s->reachable || part(s, 0)->reachable)) top_level(p, m, s);
        }
    }
}

void check(Program *p) {
    each (i, p->order) {
        Module *m = p->order.items[i];
        if (!m->resolved) continue;
        validate_module(m);
        each (j, m->body->parts) {
            Node *s = part(m->body, j);
            if (p->errors.len && invalid_reference(s)) {
                s->invalid = true;
                continue;
            }
            GUARD(top_level(p, m, s), s->invalid = true);
        }
    }
    if (p->errors.len) return;
    each (i, p->tests) {
        Module *m = p->tests.items[i];
        each (j, m->exports) {
            Node *test = lookup(&m->scope, m->exports.items[j]);
            Node *fn = test->inferred ? expand(test->inferred) : NULL;
            if (!fn || fn->form != ARROW || part(fn, 0)->parts.len || !fits(part(fn, 1), unit()))
                error(at(test), "5.7", "A test must be a function from () to ().");
            services(test, fn, p->testing, "case", 2, "5.7");
        }
    }
    entry(p);
    if (p->unused) error(at(p->unused), "3.10", "Unused name '%s'.", p->unused->name);
    each (i, p->order) {
        Module *m = p->order.items[i];
        if (m->resolved && m != p->prelude && m != p->foundation && m != p->runner) unused_names(p, m);
    }
}

Node *check_call(Program *p, Module *m, Node *call) {
    Context c = {.p = p, .module = m};
    Node *type = infer(&c, call, NULL);
    each (i, c.needs) {
        Node *need = c.needs.items[i];
        if (!atom(need, "#Files") && !atom(need, "#Fail") && !atom(need, "#Compiler"))
            error(at(call), "7.1", "A compile-time call cannot need %s.", describe(need));
    }
    return type;
}
