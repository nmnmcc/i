# Comparing the front ends

From the repository root, run `make -j8 bin/i bin/reference` and then `python3 tests/frontend.py`.
The [test](../frontend.py) builds this project, runs it and the [C reference](../frontend.c) on the same
files, and compares their output byte for byte. A difference in a batch triggers a search for the
smallest failing input in it.

The `scan` mode inserts statement separators, `layout` keeps comments, and `partial` accepts unfinished
brackets. Each row includes the token kind, line, column, matching bracket index and original spelling.
Use `count` to time scanning without printing the tokens.

The `parse` mode prints the imports, the exports and a preorder traversal of the module. Each node
gives the number of parts, needs and type arguments and the presence of an annotation, guard or
default. The `statements` mode reads a fragment as a macro would. In every mode, a rejected input
produces the rule, position and message of the first error. The comparison includes files with
invalid bytes and expressions that exceed the nesting limit.
