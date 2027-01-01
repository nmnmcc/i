// SPDX-License-Identifier: GPL-3.0-or-later
// Feed the finite models of tests/relations.py through the same parser,
// substitution, normalization and subtyping code as the compiler.
#include "compiler.h"

static Program p;
static Module m;

static void definitions(char *text) {
    reset();
    p = (Program) {0};
    m = (Module) {.file = "types.i", .path = "types"};
    // Reserve each name before reading a body that may refer to it.
    Names sources = {0};
    char *rest;
    for (char *def = strtok_r(text, ";", &rest); def; def = strtok_r(NULL, ";", &rest)) {
        char *equals = strchr(def, '=');
        if (!equals) fatal("Missing definition in %s.", def);
        Text name = copy(def, equals - def);
        Node *t = unary(DEFINE, (Token) {.text = name}, type_of(KEYS, NULL));
        t->name = name;
        t->module = &m;
        if (*name == '#') t->constructor = ++p.constructors;
        push(m.scope.bindings, t);
        push(sources, equals + 1);
    }
    each (i, sources) part(m.scope.bindings.items[i], 0) = annotation(&p, &m, sources.items[i]);
}

static int line, failed;

static void expect(Text what, Node *a, Node *b, int expected, int result) {
    if (expected == result) return;
    if (++failed <= 20)
        fprintf(stderr, "%d %s(%s, %s) expected %d, got %d\n", line, what, describe(a), describe(b), expected, result);
}

static void same_values(Node *a, Node *b, Form op, Node *result) {
    Node *reference = binary(op, (Token) {0}, a, b);
    expect("normalization", reference, result, true,
           relation_of(reference, result, false) && relation_of(result, reference, false));
}

static void compare(Text codes, Node *a, Node *b) {
    Node *data = named("Data");
    if (codes[0] != '.') expect("empty", a, b, codes[0] == '1', empty_type(a));
    if (codes[1] != '.') expect("fits", a, b, codes[1] == '1', fits(a, b));
    if (codes[2] != '.') expect("overlap", a, b, codes[2] == '1', overlaps(a, b));
    if (codes[3] != '.') expect("fits data", a, b, codes[3] == '1', fits(a, data));
    if (codes[4] != '.') expect("overlap data", a, b, codes[4] == '1', overlaps(a, data));
    if (codes[5] != '.')
        expect("fits data or other", a, b, codes[5] == '1', fits(a, binary(CHOICE, (Token) {0}, data, b)));
    if (codes[6] == '+') {
        same_values(a, b, CHOICE, unite(a, b));
        same_values(a, b, BOTH, intersect_type(a, b));
        same_values(a, b, EXCEPT, without_type(a, b));
        same_values(a, data, BOTH, intersect_type(a, data));
        same_values(a, data, EXCEPT, without_type(a, data));
    }
}

int main(void) {
    size_t capacity = 0;
    char *text = NULL;
    while (getline(&text, &capacity, stdin) > 0) {
        line++;
        text[strcspn(text, "\r\n")] = 0;
        if (*text == '@')
            definitions(text + 1);
        else {
            char *first = strchr(text, '\t');
            char *second = first ? strchr(first + 1, '\t') : NULL;
            if (!second || first - text < 6) fatal("Invalid type question on line %d.", line);
            *first++ = 0;
            *second++ = 0;
            Node *a = annotation(&p, &m, first), *b = annotation(&p, &m, second);
            compare(text, a, b);
        }
    }
    if (ferror(stdin)) fatal("Cannot read type questions.");
    free(text);
    reset();
    if (failed) fprintf(stderr, "%d failed answers\n", failed);
    return failed != 0;
}
