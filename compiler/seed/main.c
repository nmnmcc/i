// SPDX-License-Identifier: GPL-3.0-or-later
// Only Make invokes the seed. The public command line is written in i.
#include "compiler.h"

int main(int argc, char **argv) {
    if (argc == 5 && same(argv[2], "-o") && (same(argv[1], "publish") || same(argv[1], "build")))
        return bootstrap(argv[4], argv[3], same(argv[1], "publish"));
    fatal("Expected 'build|publish -o OUTPUT PROJECT'.");
}
