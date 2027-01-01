# Comparing the two compilers

From the repository root, run `make -j8 bin/i bin/pm bin/reference` and then `python3 tests/frontend.py`.
The [test](../frontend.py) builds this project, runs it and the [C reference](../reference.c) on the same
files, and compares their output byte for byte. A difference in a batch triggers a search for the
smallest failing input in it.

With `make -j8 BOOTSTRAP=/path/to/i test`, both comparison programs use the same i source.
The previous compiler builds one and the new compiler builds the other. This checks that
building with the new compiler preserves behavior, including diagnostics. The default source
build also checks the independent C implementation.

The `scan` mode inserts statement separators, `layout` keeps comments, and `partial` accepts unfinished
brackets. Each row includes the token kind, line, column, matching bracket index and original spelling.
Use `count` to time scanning without printing the tokens.

The `parse` mode prints the imports, the exports and a preorder traversal of the module. Each node
gives the number of parts, needs and type arguments and the presence of an annotation, guard or
default. The `statements` mode reads a fragment as a macro would. In every mode, a rejected input
produces the rule, position and message of the first error. The comparison includes files with
invalid bytes and expressions that exceed the nesting limit.

The `quote` and `syntax` modes compare the trees passed to macros for modules and fragments.
Strings are sequences of UTF-16 code units. Each row distinguishes a template insertion from a
literal part of the tree.

The `load` mode follows imports from the main module of a program. The `all` mode also includes
test modules and unreferenced files. The `runner` mode builds the test entry point. Compare module
paths, dependency order, test selection, the generated entry tree, and diagnostics in source order.
The [test projects](../frontend.py) include an indirect dependency and a symbolic link to an
ancestor directory.

The `resolve` mode identifies each declaration by module and position. It compares the target
of every reference, constructor and global numbers, service rows, linked libraries and diagnostics.
It also checks written types and the order in which definitions can be evaluated.
Inputs include the compiler and every example in the specification, including user-defined
macros. Both tools build native evaluators. The [resolution tests](../../compiler/src/resolution_test.i)
also use fixed results to isolate invocation order and the scope of generated definitions.

The `types` mode checks the program and compares the type of every top-level value or the complete
list of diagnostics. The `details` mode also compares the type at each expression, the choice of
integer or floating-point operations and which branches are exhaustive. It visits the checked copies
of a branch specialized for different inputs. It also compares statement numbers and source lines
for test coverage.

The `core` mode compares the portable [core program](../../compiler/src/core.i) byte for byte,
including reachable definitions, constructor numbers, tests of recursive types, symbols and source
locations. The inputs include the comparison program itself and a quoted string with an escape
whose original spelling must survive expansion.

The `emit` mode compares the complete C translation unit. The comparison program imports the
emitter and can generate its own C. The `coverage` mode compares instrumented translation units.
Both comparisons include the declarations, static data, function bodies and the entry point.

The `relations` mode reads the questions from [relations.py](../relations.py) on standard input.
The generator enumerates finite sets of values and closes recursive constructors over all possible
membership combinations. Both implementations must agree with these answers. For each normalization
test, the original type and its simplified form must contain each other.
