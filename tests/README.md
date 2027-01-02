# Testing i

Run `make -j8 test` from the repository root. Use Clang and the platform linker for the compiler,
the runtime and the programs under test. The suite also uses Python 3.10 or later, Git, pkg-config,
libpq and MariaDB Connector/C. Only the live database cases require database servers.

On Debian or Ubuntu, the development packages include `clang`, `libc6-dev`, `libpq-dev` and
`libmariadb-dev`. On Alpine, install `musl-dev`, `linux-headers`, `libpq-dev`,
`mariadb-connector-c-dev` and `tzdata` with the build tools. On macOS with Homebrew, use the
following environment if pkg-config cannot find the database clients.

```sh
export PKG_CONFIG_PATH="$(brew --prefix libpq)/lib/pkgconfig:$(brew --prefix mariadb-connector-c)/lib/pkgconfig"
```

To build and run the suite without the C seed, use `make -j8 BOOTSTRAP=/path/to/i test`.
The [starting compiler](../compiler/README.md#starting-with-an-existing-compiler) builds the
reference program from the i sources. The new generations must agree on the C they emit.
Both builds of the reference program run against the same finite models.

## What the suite checks

- [repository.py](repository.py) checks source licenses, distribution notices and example files.
- [cases.txt](cases.txt) has accepted and rejected examples for every numbered rule of Sections 3
  through 7. [cases.py](cases.py) checks the rule numbers and runs accepted programs.
  [The type check](inspection/src/assertions.i) compares inferred types with the assertions in the examples.
- `make reproduce` compares the C emitted by two successive generations of the i compiler. It checks
  byte-for-byte agreement for the compiler and its parser service. The last generation is `bin/i`. It
  formats its own sources. `make bootstrap` also runs programs with and without user macros.
  The remaining command-line tests run with that compiler or the installed copy in `I_COMPILER`.
- [frontend.py](frontend.py) compares the [compiler written in i](frontend) with the C compiler
  on modules, specification examples, invalid encodings and unfinished programs. It checks tokens,
  syntax trees, macro inputs, module graphs, generated test entries, name resolution, inferred types,
  overloads, numeric operations, exhaustiveness, diagnostics, coverage points and core programs.
- [relations.py](relations.py) checks both implementations of the type algebra against finite models. [diagnostics.py](diagnostics.py) checks
  diagnostic messages. [mistakes.py](mistakes.py) makes reproducible edits to projects. Set
  `I_MISTAKES` to change the sample size. [reuse.py](reuse.py) edits projects in steps and compares the
  diagnostics of a check that knows the unchanged modules with those of one that does not. Set `I_EDITS`
  to change its sample size and `I_SEED` to try other edits.
- [format.py](format.py) checks layout, idempotence, malformed input and file permissions. It also
  scrambles the spacing of all sources and checks that formatting restores each original file.
  [style.py](style.py) checks examples from
  the style guide. [The inspection program](inspection) checks documentation, imports and the names in
  the editor index. [editor.py](editor.py) talks to the language server over its public byte stream.
- [native.sh](native.sh) checks the compiler, package manager, language server, packages, example tests and
  program outputs. It compares both development and release builds of each file in [run](run) with
  its matching `.out`. Each example project has an
  `expected.out`. Set `I_ACCEPT=1` to update the outputs, then review the changes.
- [core.py](core.py) reads the checked core form. [static.py](static.py) checks decisions in the
  generated code, runs debug and optimized binaries, checks a tail-call trace and inspects links.
- [values.py](values.py) compiles the source produced by `show` for 400 generated values, checks
  floating-point boundaries and compiles a 70,000-character string.
- [build.py](build.py), [packages.py](packages.py), [testing.py](testing.py) and [watch.py](watch.py)
  run the CLI in temporary projects. They cover compiler replacement, cache eviction and fallback,
  package locks, shared evaluators, compile-time reads, coverage, isolated outputs, cancellation and ordered reports
  across groups of concurrent tests. A watched project must recover from an invalid manifest or
  a missing input and rerun after a change to an i module, C file, header or local dependency.
- [http_client.py](http_client.py) runs a separate HTTP peer. [process.py](process.py) exercises
  streams, task scheduling, deadlock detection with real and virtual clocks, SQLite writers and shutdown.
  The [interrupt test](process/interrupt.i) delivers a signal on a C thread while the scheduler waits.
  The last program opens many connections.
  Allow 30 seconds before starting another network test on that host.

## Running a subset

After a build, run an individual Python file directly. Set `I_COMPILER` to the absolute path of an
installed compiler to test it. For example, use `python3 tests/editor.py`. The specification checks
also need `make bin/inspection`. Run `bin/i test pkgs/std --fresh` to force the standard library tests.

`python3 tests/latency.py` measures the time from an edit to its diagnostics in the language server. It is
not a part of the suite, because its results depend on the computer.

`python3 tests/speed.py` runs the programs in [speed](speed) in i and in Go 1.22 or later, and prints the times side by
side: with one processor, and with all of them. For `pauses`, it prints the longest pause of a program that changes a
lot of data, and for `web`, the time that a server takes to answer 100,000 requests. Name programs to run only those.
The result depends on the computer here, too.

To include live database checks, set `I_POSTGRESQL`, `I_MYSQL` and `I_MARIADB` to connection URLs for
disposable test databases. See the [PostgreSQL](../pkgs/postgresql) and [MySQL](../pkgs/mysql)
guides for details. The [CI workflow](../.github/workflows/ci.yml) also runs the
[club example](../examples/club) against each service.

## Release checks

`tools/test-release.sh <platform>` builds a host archive and runs the public installer against a local
mirror on a free port. A temporary home isolates the install, upgrade, failed compiler check and rollback.
The suite then runs against the extracted archive. Finally, the installed executable rebuilds the
toolchain. The new compiler and the installed copy must agree on the generated C for both the
compiler and the parser service. The script also unpacks the rebuilt archive and compares every
installed file with the original. Choose the host from
`linux-x64`, `linux-arm64`, `linux-musl-x64`, `linux-musl-arm64` and `osx-arm64`.
The [package workflow](../.github/workflows/package.yml) assembles the tested archives and their checksums.
