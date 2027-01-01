// SPDX-License-Identifier: GPL-3.0-or-later
// A type assertion in cases.txt denotes a set of values. Compare the two
// sets in the scope of the example, independently of their printed names.
#include "compiler.h"

int main(int argc, char **argv) {
    if (argc < 4 || argc % 2) fatal("Expected a program and pairs of names and types.");
    Program p = {.library = fmt("%s/pkgs", installation())};
    load(&p, argv[1], true);
    resolve(&p);
    check(&p);
    bool ok = true;
    for (int i = 2; i < argc; i += 2) {
        Text name = argv[i], written = argv[i + 1];
        Node *binding = lookup(&p.main->scope, name);
        if (!binding || !binding->inferred) fatal("No type for %s.", name);
        Node *expected = annotation(&p, p.main, written);
        Node *actual = binding->inferred;
        if (!fits(actual, expected) || !fits(expected, actual)) {
            fprintf(stderr, "%s has type %s. Expected %s.\n", name, describe(actual), written);
            ok = false;
        }
    }
    reset();
    return ok ? 0 : 1;
}
