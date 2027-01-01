# Checking the editor index

Run `make -j8 bin/index` after building the toolchain, then run the `bin/index` command in
[the test target](../../Makefile). The test checks at least 100 files to catch an incomplete
source list.

For each project, [the test](src/main.i) builds the same [view](../../tools/ilsp/src/views.i)
as the language server. It compares the ordered occurrences with every name in the token stream.
Parts of a module path may have no occurrence. A string argument to a macro can contain names
with their own source locations. Every occurrence of a nominal type must have a definition.
