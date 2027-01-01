// SPDX-License-Identifier: GPL-3.0-or-later
#include "syntax.h"
#include "../../runtime/float_text.h"
#include <ctype.h>
#include <math.h>
#include <errno.h>
#include <limits.h>

// Validate the shape of a returned tree before allowing it into the resolver [7.1].
// In particular a string made by an i function is not a source token.
static Text contents(Token token) {
    if (!strchr(token.text, 92)) return copy(token.text + 1, strlen(token.text) - 2);
    Units units = unescape(token);
    Buffer text = {0};
    each (i, units) {
        unsigned c = units.items[i];
        if (c >= 0xd800 && c <= 0xdbff && i + 1 < units.len && (units.items[i + 1] & 0xfc00) == 0xdc00)
            c = 0x10000 + ((c - 0xd800) << 10) + (units.items[++i] - 0xdc00);
        if (!c || (c >= 0xd800 && c <= 0xdfff)) c = 0xfffd;
        if (c < 0x80)
            writef(&text, "%c", c);
        else if (c < 0x800)
            writef(&text, "%c%c", 192 | (c >> 6), 128 | (c & 63));
        else if (c < 0x10000)
            writef(&text, "%c%c%c", 224 | (c >> 12), 128 | ((c >> 6) & 63), 128 | (c & 63));
        else
            writef(&text, "%c%c%c%c", 240 | (c >> 18), 128 | ((c >> 12) & 63), 128 | ((c >> 6) & 63), 128 | (c & 63));
    }
    return text.data ? text.data : "";
}

// Read the preorder stream from runtime/expand.c. Only syntax nodes reach
// this reader. Values continue to use the ordinary grammar of i.
static int number(Text *cursor, Place place, char separator) {
    char *end;
    errno = 0;
    long n = strtol(*cursor, &end, 10);
    if (errno || end == *cursor || *end != separator || n < -1 || n > INT_MAX)
        error(place, "7.1", "Invalid field in a syntax tree.");
    *cursor = end + 1;
    return (int) n;
}

static Token string_line(Text *cursor, Place place) {
    Text start = *cursor, end = strchr(start, '\n');
    if (!end || end - start < 2 || *start != '"' || end[-1] != '"')
        error(place, "7.1", "Invalid string in a syntax tree.");
    *cursor = end + 1;
    return (Token) {.text = copy(start, end - start), .kind = STRING, .at = place};
}

// A macro can report a position in its string arguments [7.1]. Build the
// map only for an expansion that supplies positions. Both sides count UTF-16
// code units, but an escape in the source can occupy several columns.
typedef VECTOR(Place) Columns;

typedef struct {
    Node *macro;
    VECTOR(Columns) lines;
} Positions;

static void locate_arguments(Positions *map) {
    Node *args = part(map->macro, 0);
    each (i, args->parts) {
        Node *arg = part(args, i);
        Columns line = {0};
        if (arg->form == LITERAL && arg->token.kind == STRING) {
            Place p = at(arg);
            p.column++;
            Text text = arg->token.text + 1;
            while (*text && *text != '"') {
                Text start = text;
                uint32_t c = string_point(&text, p);
                push(line, p);
                if (c == '\n') {
                    push(map->lines, line);
                    line = (Columns) {0};
                } else if (c > 65535)
                    push(line, p);
                p.column += *start == '\\' ? (int) (text - start) : 1 + (c > 65535);
            }
            push(line, p);
        }
        push(map->lines, line);
    }
}

static Syntax *tree(Text *cursor, Place place, Positions *map, int depth) {
    if (depth > 1024) error(place, "7.1", "Syntax nested too deeply.");
    int line = number(cursor, place, ' '), column = number(cursor, place, ' '), count = number(cursor, place, '\n');
    if (count < 0 || column < 0) error(place, "7.1", "Invalid syntax value.");
    if (map && line >= 0) {
        place = at(map->macro);
        if (line && !map->lines.len) locate_arguments(map);
        if (line && line <= map->lines.len) {
            Columns positions = map->lines.items[line - 1];
            if (column && column <= positions.len) place = positions.items[column - 1];
        }
    }
    Syntax *s = alloc(sizeof *s);
    s->place = place;
    s->kind = contents(string_line(cursor, place));
    s->literal = string_line(cursor, place);
    s->text = contents(s->literal);
    if (map && same(s->kind, "Error")) {
        int section = 0, part = 0;
        if (sscanf(s->text, "I%2d%2d: ", &section, &part) == 2 && strlen(s->text) >= 7)
            error(place, fmt("%d.%d", section, part), "%s", s->text + 7);
        error(place, "7.1", "%s", s->text);
    }
    for (int i = 0; i < count; i++) push(s->children, tree(cursor, place, map, depth + 1));
    return s;
}

Syntax *read_argument(Text *cursor) { return tree(cursor, (Place) {0}, NULL, 0); }

typedef struct {
    int serial;
} Reader;

static bool is(Syntax *s, Text kind) { return same(s->kind, kind); }

static void expect(Syntax *s, Text kind, int count) {
    if (!is(s, kind) || (count >= 0 && s->children.len != count))
        error(s->place, "7.1", "Invalid syntax. Expected %s, received %s with %d children.", kind, s->kind,
              s->children.len);
}

static Syntax *child(Syntax *s, int i) {
    if (i < 0 || i >= s->children.len) error(s->place, "7.1", "Missing part of '%s'.", s->kind);
    return s->children.items[i];
}

static Syntax *list(Syntax *s, int i) {
    Syntax *items = child(s, i);
    expect(items, "List", -1);
    return items;
}

static Syntax *optional(Syntax *s, int i) {
    Syntax *item = child(s, i);
    if (is(item, "None")) {
        expect(item, "None", 0);
        return NULL;
    }
    expect(item, "Some", 1);
    return child(item, 0);
}

static Text name(Reader r, Syntax *s) {
    Text text = s->text;
    if (!*text || strspn(text, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_#~./?") != strlen(text))
        error(s->place, "7.1", "Invalid name '%s'.", text);
    if (ends(text, "#?")) return fmt("%s%d", copy(text, strlen(text) - 1), r.serial);
    return text;
}

static Token token(Syntax *s, Text text, Kind kind) { return (Token) {.at = s->place, .text = text, .kind = kind}; }

static Token mark(Syntax *s) { return token(s, s->kind, SYMBOL); }

static Names names(Reader r, Syntax *s) {
    Names names = {0};
    each (i, s->children) push(names, name(r, child(s, i)));
    return names;
}

static Node *literal(Syntax *s) {
    Token t = s->literal;
    if (!is(s, "String")) {
        char *end = NULL;
        errno = 0;
        if (is(s, "Float")) {
            double x = strtod(s->text, &end);
            // A subnormal result is finite even when strtod sets ERANGE.
            // Keep the decimal point and the sign of zero through expansion.
            if (!isfinite(x) || end == s->text || *end) error(s->place, "7.1", "Invalid floating-point literal.");
            char *text = alloc(32);
            i_float_text(x, text);
            t = token(s, text, FLOAT);
        } else {
            expect(s, "Int", 0);
            long long n = strtoll(s->text, &end, 10);
            if (end == s->text || *end || errno == ERANGE) error(s->place, "7.1", "Invalid numeric literal.");
            t = token(s, fmt("%lld", n), INT);
        }
    }
    return node(LITERAL, t, t.text);
}

static Node *type(Reader r, Syntax *s);
static Node *pattern(Reader r, Syntax *s);
static Node *expression(Reader r, Syntax *s);
static Node *statement(Reader r, Syntax *s);

static Nodes args(Reader r, Syntax *items) {
    Nodes a = {0};
    each (i, items->children) {
        Syntax *s = child(items, i);
        push(a, is(s, "THole") ? NULL : type(r, s));
    }
    return a;
}

static Text label(Reader r, Syntax *s) {
    Text key = name(r, s);
    if (!islower((unsigned char) *key) || strspn(key, "abcdefghijklmnopqrstuvwxyz0123456789_") != strlen(key))
        error(s->place, "7.1", "Expected a label.");
    return key;
}

static Node *members(Reader r, Syntax *s, bool types) {
    Node *x = node(KEYS, mark(s), NULL);
    bool parameters = is(s, "TParameters");
    Syntax *items = list(s, 0), *rest = child(s, 1);
    int position = 0;
    each (i, items->children) {
        Syntax *pair = child(items, i);
        expect(pair, "Tuple", parameters ? 4 : 2);
        Syntax *key = child(pair, 0), *value = child(pair, parameters ? 3 : 1);
        Node *item = types ? type(r, value) : pattern(r, value);
        if (is(key, "KLab"))
            item->label = label(r, key);
        else {
            expect(key, "KPos", 1);
            if (!same(child(key, 0)->text, fmt("%d", position++)))
                error(key->place, "7.1", "Nonconsecutive positions.");
        }
        if (parameters) {
            if (optional(pair, 1)) item->parameter = name(r, optional(pair, 1));
            if (same(child(pair, 2)->text, "True")) item->fallback = node(VAR, mark(pair), "_");
        }
        push(x->parts, item);
    }
    expect(rest, "Others", 3);
    if (same(child(rest, 0)->text, "True")) {
        Node *any = node(VAR, mark(rest), "_");
        any->rest = OTHERS;
        push(x->parts, any);
    }
    for (int i = 1; i <= 2; i++)
        if (optional(rest, i)) {
            Node *item = types ? type(r, optional(rest, i)) : pattern(r, optional(rest, i));
            item->rest = i == 1 ? POSITIONS : LABELS;
            push(x->parts, item);
        }
    return x;
}

static Node *type(Reader r, Syntax *s) {
    Token t = mark(s);
    if (is(s, "Type") || is(s, "TGroup")) return type(r, child(s, 0));
    if (is(s, "TLiteral")) return literal(child(s, 0));
    if (is(s, "TName")) {
        Text n = name(r, child(s, 0));
        Node *x = node(NAMED, token(s, n, TYPE), n);
        x->arguments = args(r, list(s, 1));
        return x;
    }
    if (is(s, "TSet") || is(s, "TParameters")) return members(r, s, true);
    if (is(s, "TGeneric")) {
        Node *x = type(r, child(s, 1));
        x->parameters = names(r, list(s, 0));
        return x;
    }
    if (is(s, "TBoth") || is(s, "TWithout"))
        return binary(is(s, "TBoth") ? BOTH : EXCEPT, t, type(r, child(s, 0)), type(r, child(s, 1)));
    if (is(s, "TOr") || is(s, "TFn")) {
        Syntax *items = list(s, 0);
        Node *result = NULL;
        each (i, items->children) {
            Syntax *item = child(items, i);
            Node *x;
            if (is(s, "TOr"))
                x = type(r, item);
            else {
                expect(item, "Arrow", 4);
                x = binary(ARROW, t, type(r, child(item, 0)), type(r, child(item, 3)));
                if (part(x, 0)->form != KEYS) error(s->place, "7.1", "Expected a set of parameters.");
                Syntax *needs = list(item, 1), *vars = list(item, 2);
                each (j, needs->children) push(x->needs, type(r, child(needs, j)));
                each (j, vars->children) {
                    Node *v = node(NAMED, t, name(r, child(vars, j)));
                    v->rest = POSITIONS;
                    push(x->needs, v);
                }
            }
            result = result ? binary(is(s, "TOr") ? CHOICE : BOTH, t, result, x) : x;
        }
        if (result) return result;
    }
    error(s->place, "7.1", "'%s' is not the syntax of a type.", s->kind);
}

static Node *variable(Reader r, Syntax *s) {
    Text n = name(r, s);
    Node *var = node(VAR, token(s, n, *n == '#' || isupper((unsigned char) *n) ? TYPE : *n == '_' ? IGNORED : NAME), n);
    var->generated = true;
    return var;
}

static Node *pattern(Reader r, Syntax *s) {
    if (is(s, "Var") || is(s, "PName")) return variable(r, s);
    if (is(s, "PWild")) return node(VAR, token(s, "_", IGNORED), "_");
    if (is(s, "PLit")) return literal(child(s, 0));
    if (is(s, "PAnn")) {
        Node *x = optional(s, 0) ? variable(r, optional(s, 0)) : node(VAR, token(s, "_", IGNORED), "_");
        x->annotation = type(r, child(s, 1));
        return x;
    }
    if (is(s, "PSet")) return members(r, s, false);
    if (is(s, "PCon")) {
        Node *x = members(r, child(s, 1), false);
        x->name = name(r, child(s, 0));
        x->token = token(s, x->name, TYPE);
        return x;
    }
    if (is(s, "PDefault")) {
        Node *x = pattern(r, child(s, 0));
        x->fallback = expression(r, child(s, 1));
        return x;
    }
    error(s->place, "7.1", "'%s' is not the syntax of a pattern.", s->kind);
}

static Node *set(Reader r, Syntax *items) {
    Node *x = node(KEYS, mark(items), NULL);
    each (i, items->children) {
        Syntax *part = child(items, i);
        Node *item;
        if (is(part, "Field")) {
            item = expression(r, child(part, 1));
            item->label = label(r, child(part, 0));
        } else {
            if (!is(part, "Spread")) expect(part, "Elem", 1);
            item = expression(r, child(part, 0));
            if (is(part, "Spread")) item->rest = POSITIONS;
        }
        push(x->parts, item);
    }
    return x;
}

static Node *branch(Reader r, Syntax *s) {
    expect(s, "Branch", 5);
    Node *pat = pattern(r, child(s, 0));
    if (pat->form != KEYS) error(s->place, "7.1", "Expected a set pattern.");
    if (optional(s, 1)) pat->guard = expression(r, optional(s, 1));
    Node *b = binary(BRANCH, mark(s), pat, expression(r, child(s, 4)));
    Syntax *needs = list(s, 2);
    each (i, needs->children) {
        Syntax *pair = child(needs, i);
        Node *service = variable(r, child(pair, 0));
        service->annotation = type(r, child(pair, 1));
        push(b->needs, service);
    }
    if (optional(s, 3)) b->annotation = type(r, optional(s, 3));
    return b;
}

static bool operation(Text name) {
    static Text operators[] = {
        "+", "-", "*", "/", "%", "<>", "==", "!=", "<", "<=", ">", ">=", "&&", "||", "negate", NULL};
    for (int i = 0; operators[i]; i++)
        if (same(name, operators[i])) return true;
    return false;
}

static Node *expression(Reader r, Syntax *s) {
    Token t = mark(s);
    if (is(s, "String") || is(s, "Int") || is(s, "Float")) return literal(s);
    if (is(s, "Var")) return variable(r, s);
    if (is(s, "Set")) return set(r, list(s, 0));
    if (is(s, "Get")) {
        Syntax *key = child(s, 1);
        bool pos = is(key, "KPos");
        Text n = pos ? literal(child(key, 0))->name : label(r, key);
        return unary(GET, token(s, n, pos ? INT : NAME), expression(r, child(s, 0)));
    }
    if (is(s, "Block")) {
        Node *x = node(BLOCK, t, NULL);
        Syntax *stmts = list(s, 0);
        each (i, stmts->children) push(x->parts, statement(r, child(stmts, i)));
        push(x->parts, expression(r, child(s, 1)));
        return x;
    }
    if (is(s, "Fn")) {
        Node *x = node(FUNCTION, t, NULL);
        x->parameters = names(r, list(s, 0));
        Syntax *branches = list(s, 1);
        if (!branches->children.len) error(s->place, "7.1", "Expected a function branch.");
        each (i, branches->children) push(x->parts, branch(r, child(branches, i)));
        return x;
    }
    if (is(s, "Call") || is(s, "Give")) {
        Syntax *callee = child(s, 0);
        Node *keys = expression(r, child(s, 1));
        if (keys->form != KEYS) error(s->place, "7.1", "Expected argument syntax.");
        if (is(callee, "Var") && operation(callee->text)) {
            if (keys->parts.len != (same(callee->text, "negate") ? 1 : 2))
                error(s->place, "7.1", "Invalid operator arity.");
            keys->form = OP;
            keys->name = callee->text;
            keys->token = token(s, keys->name, SYMBOL);
            return keys;
        }
        return binary(is(s, "Call") ? CALL : PROVIDE, t, expression(r, callee), keys);
    }
    if (is(s, "Quote")) return unary(QUOTE, t, expression(r, child(s, 0)));
    if (is(s, "Instantiate")) {
        Node *x = expression(r, child(s, 0));
        x->arguments = args(r, list(s, 1));
        return x;
    }
    if (is(s, "Macro")) {
        Node *x = unary(MACRO, t, set(r, list(s, 2)));
        x->name = name(r, child(s, 0));
        x->arguments = args(r, list(s, 1));
        return x;
    }
    error(s->place, "7.1", "'%s' is not the syntax of an expression.", s->kind);
}

static Node *statement(Reader r, Syntax *s) {
    if (is(s, "Let")) {
        Node *target = pattern(r, child(s, 0));
        return binary(BIND, mark(s), target, expression(r, child(s, 1)));
    }
    if (is(s, "Do")) return expression(r, child(s, 0));
    if (is(s, "TypeDef")) {
        Node *body = type(r, child(s, 2));
        body->parameters = names(r, list(s, 1));
        return unary(DEFINE, token(s, name(r, child(s, 0)), TYPE), body);
    }
    error(s->place, "7.1", "'%s' is not the syntax of a statement.", s->kind);
}

Node *read_syntax(Text data, Node *macro, int serial) {
    Token t = macro->token;
    Reader r = {serial};
    Syntax *s = tree(&data, t.at, &(Positions) {.macro = macro}, 0);
    if (*data && strncmp(data, "\n// ", 4)) error(t.at, "7.1", "Unexpected text after a syntax tree.");
    if (!macro->definitions) return expression(r, s);
    expect(s, "List", -1);
    Node *b = node(BLOCK, t, NULL);
    each (i, s->children) {
        Node *stmt = statement(r, child(s, i));
        if (stmt->form != DEFINE && stmt->form != BIND && stmt->form != MACRO)
            error(t.at, "7.1", "Expected definitions.");
        push(b->parts, stmt);
    }
    return b;
}
