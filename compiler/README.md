# The i compiler

Run `make -j8` at the root of the repository. The resulting commands live in `bin`. The compiler finds
its libraries relative to its real path, so an installation can move as a unit. Use `make install PREFIX="$HOME/.local"`
to install it. The build needs Clang with support for guaranteed tail calls. `CC` can name another Clang
executable. See the [build instructions](../README.md#getting-started) for prerequisites.

## Commands

A source can be a single `.i` file, a project directory or its `i.toml`. The default is the current directory.
Here are the common commands with `bin` on the path.

| Command | Result |
|---|---|
| `i check examples/tour` | Check definitions and report errors with specification section numbers. |
| `i types tests/run/types.i` | Print the types of top-level bindings. |
| `i run examples/tour` | Compile the program, run it and return its exit status. Pass arguments after `--`. |
| `i build examples/tour` | Write the executable in the project's `bin` directory. The default for a single file is `out`. |
| `i publish examples/tour -o output` | Write an optimized executable in `output`. The default directory is `publish`. |
| `i core tests/run/hello.i` | Print the checked program in the [core language](src/core.i). |
| `i emit tests/run/hello.i` | Print the generated C translation unit. |
| `i test pkgs/std` | Run the tests of the standard library. |
| `i fmt --check tests/run/hello.i` | Report a difference from the standard layout. |
| `i lsp` | Start the language server on standard input and output. |

`i run` and `i build` accept `--release` for optimization. Both `build` and `publish` accept an output
directory with `-o`. Both produce native executables. `publish` optimizes the program and removes local
symbols at link time. Panic traces use the source locations embedded by i. Use `build --release` to keep
the symbols for a native debugger. Clang and the runtime archives are build inputs. See the
[runtime guide](../runtime/README.md#linking) for platform dependencies.

The [package manager](../tools/pm) handles `add`, `remove`, `list`, `why`, `lock`, `fetch`, `update` and
`upgrade`. It is an i program built by the compiler. Projects using only bundled packages or local directories
can build without network access once the toolchain is installed.

## From source to an executable

1. [Project loading](src/modules.i) finds the modules of a package, its dependencies and the
   [predefined declarations](foundation.i). [Scanning](src/tokens.i) and [parsing](src/parser.i) keep
   source positions for errors, formatting and editor queries.
2. [Resolution](src/resolution.i) binds names and expands `@extern` declarations. [Type checking](src/checking.i) uses
   [set operations](src/algebra.i) and [type relations](src/types/witnesses.i) to infer results and needs,
   check calls and determine which cases of a match remain possible.
3. [Expansion](src/expansion.i) runs a compile-time call in a separate native process. The
   [compiler service](bridge.c) is linked into the evaluator. Its result is syntax or a value to include in
   the program. Build only projects whose compile-time code you trust.
4. The [core printer](src/core/write.i) and [C emitter](src/emission.i) share the checked bindings, entry
   points and decisions about argument placement. The emitter selects direct calls, constants, field
   offsets, service slots and ownership transfers before execution. An open set can still require a key
   lookup. A call through a function value keeps a uniform calling convention.
5. The [driver](src/driver/build.i) invokes Clang with the translation unit, any C companions and static
   archives. It builds in a private directory before replacing an output file.

## Compiler passes

The [scanner](src/tokens.i) reads UTF-16 code units and records both the
spelling and the position of each token. It pairs brackets while reversing the token stream. A closing
bracket contributes an index to the stack and its opener takes the index off it.

The [parser](src/parser.i) reads a whole module or the statements that a macro passes to
`#Compiler.parse`. Its [tree](src/syntax.i) represents a set, a set pattern and a set type with the
same fields for keys, defaults and spreads. It keeps the spelling and source position of each operator
when it expands a pipe into a call.

The [project loader](src/packages.i) calls the [package manager](../tools/pm) as a library.
The [module loader](src/modules.i) assigns a file number on the first visit and records the module
in dependency order after visiting its imports. A second visit before that point means an import
cycle. The standard library comes first even when a use of a name from the prelude loads another
module late in the compilation.

The [resolver](src/resolution.i) gives each definition a number. A use carries that number so that a
recursive value can refer to itself without a cycle in the tree. [Declarations](src/declarations.i)
include `@extern` bindings. The [dependency groups](src/groups.i) identify recursive types and
functions that need repeated inference. A [template](src/templates.i) qualifies free names in its
defining module and retains insertions for type checking. The [queue](src/invocations.i) orders
compile-time calls by their dependencies. Its evaluator is supplied by the caller during testing.

The [type algebra](src/algebra.i) uses the [same tree](src/types.i) for written and inferred types.
A structural proof can establish inclusion directly. The [witness search](src/types/witnesses.i)
asks whether there is a finite value in the first type but outside the second. For a closed family
of recursive constructors, [membership tests](src/types/finite.i) can share a table of all answers
that a finite tree can give. If the table would grow too large, the general search still applies.
For a named type without arguments, one search per definition determines whether it has a finite
value. This includes the check for a common provider when two calls need the same service.
[Normalization](src/types/normalize.i) narrows products without losing the relationships between
their fields. [Placement](src/types/placements.i) assigns named arguments before positional ones.

The [checker](src/checking.i) computes the types and services of definitions in dependency order.
[Inference](src/inference.i) estimates the results of mutually recursive functions together.
A [specialized branch](src/check/specialize.i) has its own local names and inferred types, so the
same expression in two overloads can use different numeric instructions. The [results](src/typing.i)
also record which last patterns cover all remaining inputs. After a name error, the
[analysis](src/analysis.i) skips dependent statements and still checks unrelated definitions.

`i check` and the editor do not check a module again if nothing that its check depends on has changed.
An [interface](src/interfaces.i) is a digest of what other modules can observe: the exports, the type
definitions and the type of each value, including an inferred one. The key of a module covers its source,
the results of its compile-time calls and the interfaces of the modules that it refers to. A change to
the body of a function therefore leads to a new check of that module alone, unless it changes a type. A
module that was valid under the same key gets the recorded types of its definitions. Names are resolved
every time. A module with an error is never recorded.

[Reachability](src/reachability.i) starts at the host, the entry point and statements that have to
run during initialization. It distinguishes a direct call from a use of a function as a value. The
[core printer](src/core/write.i) uses the resulting selection to number symbols and write a portable
description of the checked program. [Coverage](src/coverage.i) numbers the original statements before
expansion so that copies of a branch report hits at the same source position.

The [emitter](src/emission.i) places immutable objects before function bodies. It selects
[entry points](src/emit/entries.i) for known layouts, writes [closures](src/emit/closures.i) and
their captures, and transfers ownership of arguments before [tail calls](src/emit/calls.i).
The output includes the list of external declarations for Clang to check.

The body of a function is first a list of [steps](src/emit/code.i), which name the places that they use. One pass over
them, from the last to the first, decides about [ownership](src/emit/ownership.i): a part of a value is read where it
is, and the last use of a slot takes its reference, so that a value with one owner can change in place. Only then do
the steps become C.

If a function gives a part of a record away and then needs only other parts of it, it [opens](src/emit/opening.i) the
record. In `#Node(..node, keys = arrays.insert(node.keys, i, key))` nothing else may have the node. Then its parts move to
slots, the array changes in place, and the new record takes the memory of the old one. Otherwise each part gets another
reference, and the old record stays as it is.

The type checker records which values can come to a [pattern](src/emit/patterns.i). If a value that has the constructor of
a pattern always has its type, the test looks only at the constructor, and not at the parts.

Another pass over all functions finds the parameters that they only read and [borrow](src/emit/borrowing.i). The caller
keeps such a value until the function returns, and nobody counts a reference. A function that is used as a value takes
a reference to each argument, because its callers do not know it.

The compiler cannot see what a C function does. It owns its arguments, unless its declaration says `plain = #True()`. Then
it borrows them in the same way. The caller asks after each call whether the function has failed, because every number can
be a result. Clang removes the question if it puts a function in place that cannot fail. A result that is no number is a
part of an argument, such as an element of an array. Nothing counts it as long as the argument stays where it is. If the
function gives that argument away before the last use of the part, the part gets a reference, because the argument could
not change in place otherwise.

The steps keep integers, floating-point numbers and Booleans in variables of their own C types. A function whose
[types](src/emit/kinds.i) say that an argument or the result is always such a number passes it as the bits of a word, and
nothing has to be allocated or checked. For a result this is not enough: a tail call passes on what another function returns.
So a [pass over all functions](src/emit/results.i) finds those that can only return numbers. `I_LOST` is the word that
such a function returns when it fails. It can also be a result, and then `i_leaving` tells the two apart. Callers that do
not know a function use a general entry, which converts the arguments and the result. A function that needs no services
gets none.

A recursive function often begins with a simple case. If this case takes only a few steps, they become a
[head](src/emit/heads.i), which C puts where the function is called, so that only the other cases need a call.

A function that [can come to call itself](src/emit/cycles.i) asks at its start whether another task waits or whether its
task is cancelled. The others do not ask, because they end soon, and a task must not end between two functions of which one
has taken a value and the other one returns it.

A function that returns releases exactly the slots that can have a value at that point. Only the way out of a function
that fails looks at all of them.

A function that is called where it stands, such as the branches of `|>`, becomes a part of its caller. The branches of a
function and those of a match are the same step.

Run `make -j8` to build the compiler and package manager, then `bin/i test compiler` for unit tests.
The [comparison program](../tests/frontend) compares the front ends of both compilers on whole projects.

## Building the compiler with itself

`make -j8` builds the toolchain from source in three stages.

1. Clang builds the [seed](seed). Make puts a copy in `bin/bootstrap/bin`. The seed builds
   the package manager with a [small entry point](seed/graph.i) that reads a dependency graph.
   This step needs no user macros.
2. The seed builds `bin/i1` from the [compiler project](src/main.i). This first generation uses the
   package manager as a library. It runs `publish` on the same project to build `bin/i2`.
3. The second generation emits the parser for macro evaluators. Make copies `bin/i2` to `bin/i`,
   which builds the package manager and language server using those evaluators.

Run `make -j8 reproduce` to compare the C that `bin/i1` and `bin/i` emit for the compiler and for the
parser service. The seed has a simpler code generator, so its C can differ. `make -j8 bootstrap` adds
sample programs. The installation includes `i`, `pm` and the language server. Only `i` needs to be on
`PATH`.

### Starting with an existing compiler

A single compatible i executable can replace the first step. Use the same setting for every
invocation of Make. For example, to rebuild and test with an installed compiler, run

```sh
make -j8 BOOTSTRAP="$HOME/.local/bin/i"
make -j8 BOOTSTRAP="$HOME/.local/bin/i" test
```

Make copies the executable into a private installation with the libraries and headers from the
checkout. It follows symbolic links and notices a change of compiler even if the new file has
an older timestamp. The executable must run on the host, support `publish`, understand the
compiler sources and emit code compatible with the current runtime. The build still uses Clang.
It needs neither the C seed nor a separate package manager.

The two new generations must emit identical C for the compiler and the parser service. The
starting executable may implement an earlier code generator. The [comparison test](../tests/frontend)
builds the same project with that executable and `bin/i`. Each release archive also has to
[rebuild the toolchain](../tools/test-release.sh) and reproduce the generated C and the
contents of the original installation.

The [Nix check](../flake.nix) builds the toolchain twice. The second [derivation](../nix/package.nix)
excludes the seed directory from its source and rejects references to the previous installation
in its output. Both derivations run `make reproduce` and test the installed compiler.
The final check compares the two installation trees, including the static libraries.

## Building and running programs

The [driver](src/driver/programs.i) releases the module graph before starting Clang or the program.
It [constructs the command](src/driver/build.i) from the target platform, build mode and the external
functions that the program uses. The compiler and its children report leaks separately. Set
`I_COMPILER_LEAKS=1` to check the compiler.

[Expansion](src/expansion.i) builds a native evaluator with only the code that the call needs.
[Closed syntax arguments](src/expansion/stream.i) travel separately from the executable. Within
one compilation, calls to a resolved function with only those arguments share the checked evaluator
when the argument labels match in order. Explicit type arguments and coverage require separate
evaluators. Each execution gets its own inputs, working directory and record of file reads.
The [compiler service](bridge.i) uses the same parser as the command line. Make builds it from
a copy of the compiler sources with a different entry point and no package dependencies, so the
package manager can use macros during its own build. Only evaluators link `libexpand.a`.
The [C interface](bridge.c) gives a returned `#Syntax` the same shape as the caller's values,
so pattern matching still compares addresses. The compiler [checks returned trees](src/expansion/trees.i)
and [maps positions](src/expansion/positions.i) to the original string arguments.

The [cache](src/driver/cache.i) records each file that a macro reads, including failed lookups.
The [test driver](src/driver/test_keys.i) uses these inputs when it identifies a test.
The [watcher](src/driver/watch.i) tracks them alongside the source files and manifests of the
project and its local dependencies. Each build and test runs in a new scope. On a change, the
watcher cancels the current test and waits for cleanup before starting the next build.

## Layout

`i fmt` accepts files, directories or `-` for standard input. Use `--check` in automation. Read the
[style guide](../style/README.md) for the conventions that the formatter implements.

The [formatter](src/formatting.i) reads the file twice, once with the statement separators
inferred by the scanner and once with the comments and original spelling. It [groups brackets
and attaches comments](src/formatting/pieces.i) before sorting imports. [Line breaks](src/formatting/flow.i)
determine indentation and alignment. The formatter parses a changed result and checks its
statements, imports and comments before replacing the original file.

## Tests

Test functions are exported by modules ending in `_test`. Use `--filter name` for a subset, `--seed n` to
reproduce generated inputs, `--timeout seconds` to limit a test, `--verbose` for individual results and
`--json` for machine-readable output. `--watch` watches project inputs. `--update` writes snapshots and
`--bench` measures benchmarks in an optimized build. See the [test guide](../tests/README.md).

Tests run in groups of up to 16. Results appear in module and export order. Each test has its own
time limit. Waiting for a group to finish keeps later tests from using that time. Benchmarks run one
at a time.

### Results that are kept

The default project result file is `obj/test/results.json`. Use `--results file` to name another one and
`--fresh` to run tests again. The compiler includes code, dependencies and compile-time inputs in the
decision to reuse a result. Tests that ask for live external services can run again even when code is unchanged.

The [build cache](src/driver/cache.i) separately keeps binaries for `run` and compile-time calls, expansion
results with no observed file reads, and the types of valid modules. A result of a compile-time call is found
by the sources that the call can run, without compiling them. If these have changed, the generated C decides. A program with C companions, external libraries or coverage instrumentation
bypasses the disk cache. `I_CACHE` selects an absolute directory. Set `I_CACHE=off` to disable the
disk cache. This setting does not affect how many evaluators the compiler builds for one program.

### Coverage

`i test --coverage` collects statement coverage in a debug build. It also records statements reached during
expansion. The [test program](../tests/testing.py) checks the report, including LCOV output.

## Editor

The [language server](../tools/ilsp) is an i project. It uses the same compiler modules as `i check` and
`i fmt`. Its [protocol process](../tools/ilsp/src/server.i) owns the open documents. A child process
checks a snapshot using an overlay of those documents on disk. An edit ends the old process and
discards its replies. A speculative rename or completion uses a separate view. An editor expansion
has ten seconds to run. The command-line compiler imposes no such limit.

The [Visual Studio Code extension](../editors/vscode) supplies highlighting and starts the server in
trusted workspaces. The server checks `@extern` declarations. Clang checks the adjacent `.c` file during a build.
