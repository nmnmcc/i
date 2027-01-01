// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"
#include <errno.h>

Node *node(Form form, Token t, Text name) {
    Node *x = alloc(sizeof(Node));
    x->form = form;
    x->token = t;
    x->name = name;
    return x;
}

Node *unary(Form form, Token t, Node *a) {
    Node *x = node(form, t, t.text);
    push(x->parts, a);
    return x;
}

Node *binary(Form form, Token t, Node *a, Node *b) {
    Node *x = unary(form, t, a);
    push(x->parts, b);
    return x;
}

typedef struct {
    Tokens tokens;
    int pos, depth;
    Module *module;
} Parser;

static Token token(Parser *p, int i) { return p->tokens.items[i < p->tokens.len ? i : p->tokens.len - 1]; }

static Token peek(Parser *p, int offset) { return token(p, p->pos + offset); }

static bool is(Parser *p, Text s) { return same(peek(p, 0).text, s); }

static Token next(Parser *p) {
    Token t = peek(p, 0);
    if (t.kind == END) error(t.at, "3.5", "Unexpected end of file.");
    p->pos++;
    return t;
}

static bool take(Parser *p, Text s) {
    if (!is(p, s)) return false;
    ++p->pos;
    return true;
}

static void expect(Parser *p, Text s) {
    if (!take(p, s)) error(peek(p, 0).at, "3.5", "Expected '%s', found '%s'.", s, peek(p, 0).text);
}

static void enter(Parser *p) {
    if (++p->depth > 512) error(peek(p, 0).at, "3.5", "Expression nested too deeply.");
}

static Token name(Parser *p, bool type, bool ignore) {
    Token t = next(p);
    if (t.kind != NAME && !(type && t.kind == TYPE) && !(ignore && t.kind == IGNORED))
        error(t.at, "3.5", "Expected a name.");
    return t;
}

static bool qualified(Parser *p) {
    return peek(p, 0).kind == NAME && same(peek(p, 1).text, ".") && peek(p, 2).kind == TYPE;
}

static Token type_name(Parser *p) {
    Token t = next(p);
    if (t.kind == NAME && take(p, ".") && peek(p, 0).kind == TYPE) {
        t.text = fmt("%s.%s", t.text, next(p).text);
        t.kind = TYPE;
    }
    if (t.kind != TYPE) error(t.at, "3.5", "Expected a type name.");
    return t;
}

static bool literal(Parser *p) {
    Kind k = peek(p, 0).kind;
    return k == STRING || k == INT || k == FLOAT || is(p, "-");
}

static Node *constant(Parser *p) {
    bool minus = take(p, "-");
    Token t = next(p);
    if (minus) {
        if (t.kind != INT && t.kind != FLOAT) error(t.at, "3.5", "Expected a number.");
        t.text = fmt("-%s", t.text);
    }
    if (t.kind == INT) {
        errno = 0;
        long long value = strtoll(t.text, NULL, 10);
        if (errno) error(t.at, "3.2", "Integer out of range.");
        t.text = fmt("%lld", value);
    }
    return node(LITERAL, t, t.text);
}

static Node *type_with(Parser *p, int min, bool result);

static Node *type(Parser *p, int min) { return type_with(p, min, false); }

static Node *postfix(Parser *p);
static Node *keys(Parser *p, Form mode, bool branch);
static Node *expression(Parser *p, int min);
static Node *block(Parser *p, bool file);

static Names parameters(Parser *p, Node ***sites) {
    Names names = {0};
    Nodes variables = {0};
    if (take(p, "[")) {
        do {
            Token t = type_name(p);
            if (t.text[0] == '#' || index_of(names, t.text) >= 0)
                error(t.at, "4.2", "Invalid or repeated type parameter.");
            push(names, t.text);
            if (documents) push(variables, node(NAMED, t, t.text));
        } while (take(p, ",") && !is(p, "]"));
        expect(p, "]");
    }
    *sites = variables.items;
    return names;
}

static void arguments(Parser *p, Node *x) {
    expect(p, "[");
    do {
        Node *arg = take(p, "_") ? NULL : type(p, 0);
        push(x->arguments, arg);
    } while (take(p, ",") && !is(p, "]"));
    expect(p, "]");
}

static bool starts_function(Parser *p, int pos, bool in_type) {
    Token open = token(p, pos);
    if (!same(open.text, "(")) return false;
    int after = open.close + 1;
    if (same(token(p, after).text, "<-") && same(token(p, after + 1).text, "(")) after = token(p, after + 1).close + 1;
    Text s = token(p, after).text;
    return same(s, "->") || (!in_type && same(s, "{"));
}

static Node *type_with(Parser *p, int min, bool result) {
    enter(p);
    Node **variables;
    Names params = parameters(p, &variables);
    Token t = peek(p, 0);
    Node *x;
    bool arrow = starts_function(p, p->pos, true);
    if (arrow) {
        x = unary(ARROW, t, keys(p, NAMED, false));
        if (take(p, "<-")) {
            expect(p, "(");
            while (!is(p, ")")) {
                bool more = take(p, "..");
                Node *need = type(p, 0);
                if (more) need->rest = POSITIONS;
                push(x->needs, need);
                if (!take(p, ",")) break;
            }
            expect(p, ")");
        }
        expect(p, "->");
        push(x->parts, type_with(p, 0, true));
    } else if (is(p, "("))
        x = keys(p, NAMED, false);
    else if (take(p, "{")) {
        x = type(p, 0);
        expect(p, "}");
    } else if (literal(p))
        x = constant(p);
    else if (take(p, "~"))
        x = unary(INSERT, t, postfix(p));
    else {
        t = type_name(p);
        x = node(NAMED, t, t.text);
    }
    if (is(p, "[")) {
        if (x->parameters.len) {
            Node *application = node(NAMED, t, NULL);
            arguments(p, application);
            if (x->parameters.len != application->arguments.len)
                error(t.at, "4.2", "Incorrect number of type arguments.");
            each (i, application->arguments)
                if (!application->arguments.items[i]) error(t.at, "4.2", "Expected a written type argument.");
            if (documents && p->module) push(p->module->written, x);
            x = substitute(x, (Substitution) {x->parameters, application->arguments});
            x->variables = NULL;
            x->parameters = (Names) {0};
        } else
            arguments(p, x);
    }
    for (;;) {
        int prec = is(p, "|") ? 1 : is(p, "&") || is(p, "-") ? 2 : 0;
        if (prec <= min) break;
        if (is(p, "&")) {
            if (result) break;
            if (arrow && !starts_function(p, p->pos + 1, true))
                error(peek(p, 0).at, "3.5", "Expected another function type after '&'.");
        }
        Token op = next(p);
        Node *y = type_with(p, prec, result);
        x = binary(same(op.text, "|") ? CHOICE : same(op.text, "-") ? EXCEPT : BOTH, op, x, y);
    }
    if (params.len) {
        x->parameters = params;
        x->variables = variables;
    }
    p->depth--;
    return x;
}

static Node *pattern(Parser *p) {
    if (is(p, "(")) return keys(p, BIND, false);
    if (literal(p)) return constant(p);
    if (peek(p, 0).kind == TYPE || qualified(p)) {
        Token t = type_name(p);
        Node *x = keys(p, BIND, false);
        x->name = t.text;
        x->token = t;
        return x;
    }
    if (is(p, "~")) {
        Token t = next(p);
        return unary(INSERT, t, postfix(p));
    }
    Token t = name(p, false, true);
    Node *x = node(VAR, t, t.text);
    if (take(p, ":")) x->annotation = type(p, 0);
    return x;
}

// Sets, patterns and types have the same keys. A spread in an expression adds values in source order.
static Node *keys(Parser *p, Form mode, bool branch) {
    enter(p);
    Node *x = node(KEYS, peek(p, 0), NULL);
    expect(p, "(");
    Names labels = {0};
    bool positions = false, others = false;
    while (!is(p, ")") && !(branch && is(p, "?"))) {
        Token start = peek(p, 0);
        Text label = NULL, parameter = NULL;
        Rest rest = SINGLE;
        if (take(p, "..")) {
            rest = mode != KEYS && take(p, "=")                               ? LABELS
                   : mode != KEYS && (is(p, ",") || is(p, ")") || is(p, "?")) ? OTHERS
                                                                              : POSITIONS;
            if (mode != KEYS) {
                if (mode == BIND && (others || (positions && rest != LABELS)))
                    error(start.at, "3.8", "Repeated rest pattern.");
                positions = true;
                others = rest != POSITIONS;
            }
        } else {
            if (start.kind == NAME && same(peek(p, 1).text, "=")) {
                label = next(p).text;
                next(p);
                if (index_of(labels, label) >= 0) error(start.at, "3.8", "Repeated label '%s'.", label);
                push(labels, label);
            } else if (mode == NAMED && start.kind == NAME && same(peek(p, 1).text, ":")) {
                parameter = next(p).text;
                next(p);
            }
            if (others || (mode == BIND && positions && !label)) error(start.at, "3.8", "Misplaced item after '..'.");
        }
        Node *item = rest == OTHERS  ? node(VAR, start, "_")
                     : mode == NAMED ? type(p, 0)
                     : mode == BIND  ? pattern(p)
                                     : expression(p, 0);
        item->rest = rest;
        item->label = label;
        item->parameter = parameter;
        if (documents && (parameter || label)) {
            item->key_place = alloc(sizeof(Place));
            *item->key_place = start.at;
        }
        if (mode != KEYS && take(p, "=")) {
            if (mode == BIND)
                item->fallback = expression(p, 0);
            else {
                expect(p, "_");
                item->fallback = node(VAR, start, "_");
            }
        }
        push(x->parts, item);
        if (!take(p, ",")) break;
    }
    if (branch && take(p, "?")) x->guard = expression(p, 0);
    expect(p, ")");
    p->depth--;
    return x;
}

static Node *function(Parser *p) {
    Node *fn = node(FUNCTION, peek(p, 0), NULL);
    fn->parameters = parameters(p, &fn->variables);
    do {
        Token start = peek(p, 0);
        Node *branch = unary(BRANCH, start, keys(p, BIND, true));
        if (take(p, "<-")) {
            expect(p, "(");
            while (!is(p, ")")) {
                Token s = name(p, false, true);
                Node *binding = node(VAR, s, s.text);
                expect(p, ":");
                binding->annotation = type(p, 0);
                push(branch->needs, binding);
                if (!take(p, ",")) break;
            }
            expect(p, ")");
        }
        if (take(p, "->")) branch->annotation = type_with(p, 0, true);
        Node *body = block(p, false);
        push(branch->parts, body);
        push(fn->parts, branch);
    } while (take(p, "&"));
    return fn;
}

static Node *primary(Parser *p) {
    Token t = peek(p, 0);
    if (literal(p)) return constant(p);
    if (is(p, "[") || starts_function(p, p->pos, false)) return function(p);
    if (is(p, "(")) return keys(p, KEYS, false);
    if (is(p, "{")) return block(p, false);
    if (take(p, "@")) {
        Text n = name(p, false, false).text;
        if (take(p, ".")) n = fmt("%s.%s", n, name(p, false, false).text);
        Node *x = node(MACRO, t, n);
        if (is(p, "[")) arguments(p, x);
        Node *args = keys(p, KEYS, false);
        push(x->parts, args);
        return x;
    }
    if (t.text[0] == 96) {
        next(p);
        return unary(QUOTE, t, primary(p));
    }
    if (take(p, "~")) return unary(INSERT, t, postfix(p));
    t = name(p, true, true);
    return node(VAR, t, t.text);
}

static Node *postfix(Parser *p) {
    enter(p);
    Node *x = primary(p);
    for (;;) {
        if (take(p, ".")) {
            Token t = next(p);
            if (t.kind != NAME && t.kind != TYPE && t.kind != INT) error(t.at, "3.5", "Expected a key.");
            x = unary(GET, t, x);
        } else if (peek(p, 0).at.line != peek(p, -1).at.line)
            break;
        else if (is(p, "(")) {
            Token t = peek(p, 0);
            x = binary(CALL, t, x, keys(p, KEYS, false));
        } else if (is(p, "["))
            arguments(p, x);
        else
            break;
    }
    p->depth--;
    return x;
}

static int precedence(Text s) {
    if (same(s, "<-")) return 1;
    if (same(s, "|>")) return 2;
    if (same(s, "||")) return 3;
    if (same(s, "&&")) return 4;
    if (same(s, "==") || same(s, "!=") || same(s, "<") || same(s, ">") || same(s, "<=") || same(s, ">=")) return 5;
    if (same(s, "<>")) return 6;
    if (same(s, "+") || same(s, "-")) return 7;
    if (same(s, "*") || same(s, "/") || same(s, "%")) return 8;
    return 0;
}

static Node *expression(Parser *p, int min) {
    enter(p);
    Node *x;
    if (is(p, "-") && peek(p, 1).kind != INT && peek(p, 1).kind != FLOAT) {
        Token op = next(p);
        x = unary(OP, op, expression(p, 8));
        x->name = "negate";
    } else
        x = postfix(p);
    bool compared = false;
    int prec;
    while ((prec = precedence(peek(p, 0).text)) > min) {
        Token op = next(p);
        if (prec == 5 && compared) error(op.at, "3.5", "Comparisons do not chain.");
        if (prec == 5) compared = true;
        Node *y = prec <= 2 ? postfix(p) : expression(p, prec);
        if (prec == 2) {
            if (y->form != CALL) y = binary(CALL, op, y, node(KEYS, op, NULL));
            Nodes *args = &part(y, 1)->parts;
            push(*args, NULL);
            memmove(args->items + 1, args->items, (args->len - 1) * sizeof(Node *));
            args->items[0] = x;
            x = y;
        } else
            x = binary(prec == 1 ? PROVIDE : OP, op, x, y);
    }
    p->depth--;
    return x;
}

static Node *statement(Parser *p) {
    Token t = peek(p, 0);
    if (t.kind == TYPE && same(peek(p, 1).text, "=")) {
        p->pos += 2;
        return unary(DEFINE, t, type(p, 0));
    }
    int i = p->pos;
    if (is(p, "~"))
        i += 2;
    else if (qualified(p))
        i += 3;
    else if (t.kind == TYPE)
        ++i;
    if (same(token(p, i).text, "("))
        i = token(p, i).close + 1;
    else if (i == p->pos)
        i += is(p, "-") ? 2 : 1;
    if (same(token(p, i).text, "=") || same(peek(p, 1).text, ":")) {
        Node *target = pattern(p);
        expect(p, "=");
        Node *value = expression(p, 0);
        if (t.external > 0) {
            if (target->form != VAR || !target->annotation || target->annotation->form != ARROW || value->form != VAR ||
                value->token.kind != NAME)
                error(t.at, "6.1", "Expected a function signature and a C symbol.");
            Node *type = target->annotation;
            if (t.external == 1) {
                bool listed = false;
                each (i, type->needs)
                    if (atom(type->needs.items[i], "#Foreign")) listed = true;
                if (!listed) push(type->needs, node(NAMED, t, "#Foreign"));
            }
            value->form = FOREIGN;
        }
        return binary(BIND, t, target, value);
    }
    return expression(p, 0);
}

static Node *block(Parser *p, bool file) {
    Node *b = node(BLOCK, peek(p, 0), NULL);
    if (!file) expect(p, "{");
    while (take(p, ";")) {
    }
    while (!is(p, file ? "" : "}")) {
        Node *s = statement(p);
        if (s->token.external > 0 && (!file || s->form != BIND || part(s, 1)->form != FOREIGN))
            error(at(s), "6.1", "A C region contains only top-level function declarations.");
        if (file && s->form != BIND && s->form != DEFINE && s->form != MACRO)
            error(at(s), "3.12", "Expected a top-level definition.");
        push(b->parts, s);
        if (!take(p, ";")) break;
        while (take(p, ";")) {
        }
    }
    if (!file) {
        expect(p, "}");
        Node *last = b->parts.len ? part(b, b->parts.len - 1) : NULL;
        if (!last || last->form == BIND || last->form == DEFINE)
            error(at(b), "3.12", "A block must end with an expression.");
    } else if (!is(p, ""))
        error(peek(p, 0).at, "3.4", "Expected a statement separator.");
    return b;
}

Node *parse_statements(Text source) {
    Parser parser = {.tokens = scan("region", source)}, *p = &parser;
    Node *b = node(BLOCK, peek(p, 0), NULL);
    while (!is(p, "")) {
        if (take(p, ";")) continue;
        push(b->parts, statement(p));
        if (!is(p, "") && !take(p, ";")) error(peek(p, 0).at, "3.4", "Expected a statement separator.");
    }
    return b;
}

static bool group(Parser *p) {
    return is(p, "(") && !same(token(p, peek(p, 0).close + 1).text, "=") && !starts_function(p, p->pos, false);
}

void parse(Module *m, Text source) { parse_tokens(m, scan(m->file, source)); }

void parse_tokens(Module *m, Tokens tokens) {
    Parser parser = {.tokens = tokens, .module = m}, *p = &parser;
    m->libraries = parser.tokens.libraries;
    bool imports = false;
    if (group(p))
        for (int i = p->pos; i < peek(p, 0).close; i++)
            if (same(token(p, i).text, "/")) imports = true;
    if (imports) {
        next(p);
        while (!is(p, ")")) {
            Import im = {.origin = peek(p, 0)};
            if (peek(p, 0).kind == NAME && same(peek(p, 1).text, "=")) {
                im.explicit_alias = true;
                im.alias = next(p).text;
                next(p);
            }
            if (take(p, "(")) {
                while (!is(p, ")")) {
                    Token imported = name(p, true, false);
                    push(im.sites, imported);
                    push(im.names, imported.text);
                    if (!take(p, ",")) break;
                }
                expect(p, ")");
                expect(p, "=");
            }
            im.path_place = peek(p, 0).at;
            Text last = name(p, false, false).text;
            im.path = last;
            do {
                expect(p, "/");
                last = name(p, false, false).text;
                im.path = fmt("%s/%s", im.path, last);
            } while (is(p, "/"));
            im.alias_place = im.alias ? im.origin.at : peek(p, -1).at;
            if (!im.alias) im.alias = last;
            push(m->imports, im);
            if (!take(p, ",")) break;
        }
        expect(p, ")");
        while (take(p, ";")) {
        }
    }
    if (group(p)) {
        next(p);
        while (!is(p, ")")) {
            Token t = name(p, true, false);
            if (take(p, "(")) {
                expect(p, "..");
                expect(p, ")");
                push(m->open, t.text);
            }
            if (index_of(m->exports, t.text) >= 0) error(t.at, "3.14", "Repeated export '%s'.", t.text);
            push(m->exports, t.text);
            if (documents) push(m->exported, t);
            if (!take(p, ",")) break;
        }
        expect(p, ")");
        while (take(p, ";")) {
        }
    }
    m->body = block(p, true);
}
