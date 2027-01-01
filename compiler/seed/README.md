# The source bootstrap

This C11 program builds the first generation of the [i compiler](../src/main.i) when there
is no previous compiler. It has a private interface for [Make](../../Makefile).

1. `build -o DIR PROJECT` builds the package manager with [a smaller entry point](graph.i).
   It reads the compiler's package graph before the full command line can expand its macros.
2. `publish -o DIR PROJECT` builds `bin/i1` from the compiler project. That generation builds
   the compiler, which supplies the parser service and builds the other tools.
3. `emit PROJECT` writes C for comparison with the next two generations. Run `make -j8 reproduce`
   to check the compiler and the parser service.

The [reference program](../../tests/reference.c) uses the same modules to check the i implementation
on both valid and invalid programs. The [type tests](../../tests/relations.c) also use the solver.
The installed toolchain contains none of these programs. A build that starts from a
[compatible i executable](../README.md#starting-with-an-existing-compiler) can omit this entire directory.
