# Checking the repository with i

Run `make -j8 bin/inspection`. This program uses the [compiler](../../compiler) and the
[language server](../../tools/ilsp) as libraries.

- `bin/inspection style` checks documentation and imports in the compiler, tools, packages,
  examples and test helpers. The [check](src/style.i) reads the same comments as the editor.
- `bin/inspection types FILE NAME TYPE ...` checks the inferred types of definitions. The
  [check](src/assertions.i) reads each expected type in the scope of the input and checks
  inclusion in both directions. [cases.py](../cases.py) supplies the examples.
- `bin/inspection index PROJECT ...` checks name occurrences. Use the list in the
  [test target](../../Makefile). The check requires at least 100 files to catch an incomplete
  source list.

For each project, [the index check](src/index.i) builds the same [view](../../tools/ilsp/src/views.i)
as the language server. It compares the ordered occurrences with every name in the token stream.
Parts of a module path may have no occurrence. A string argument to a macro can contain names
with their own source locations. Every occurrence of a nominal type must have a definition.
