# Working on i

## Principles

- **Simplicity first.** Prefer removing a concept to adding one. A feature that can be a library function is one. Choose
  the data structures first: with the right ones, special cases disappear.
- **Measure.** State performance claims with the numbers that support them. Write the simple version, measure it, and only
  then make it faster. Go is the standard: no program should be slower in i than in Go, least of all with one processor.
- **Be exact.** Report what works, what does not, and what was not tried.
- **Read the source of truth.** The specification defines behavior; the code and the tests must agree with it.
- **Know the reasons.** [`DESIGN.md`](DESIGN.md) says why i is as it is, and what was decided against. Check a proposal
  against it.

## Deciding what to do

- Think a design through before you write code, and state its structure first.
- Read how the reference projects solve a problem before you design a solution:
  [Effect](https://github.com/Effect-TS/effect), [ZIO](https://github.com/zio/zio),
  [Blood](https://github.com/anomalyco/blood), [Drizzle](https://github.com/drizzle-team/drizzle-orm),
  [Go](https://github.com/golang/go), and [Racket](https://github.com/racket/racket). Read their source, not only their
  documentation. Where it answers a question, follow it; ask only where they contradict each other or the design of i.
  Compare speed by running the same program with both.
- Finish a part before you start the next one. The [roadmap](ROADMAP.md#principles) says what finished means.
- Remove the limits that you find in your work before the next large step. Only what cannot be removed becomes a known
  limit in the roadmap, with the reason.
- Decide whether the toolchain needs a feature by the projects of its users, which can be larger and slower than this
  repository. If you give up a planned item, say so in your report, not only in a document.
- Let real programs show what is missing. The examples include programs that were written to find out.

## Changing the language

A change to the language changes three things together:

1. the rule in `SPEC.md`,
2. an accepted and a rejected example in `tests/cases.txt`,
3. the implementation.

The test suite fails if a rule has no examples. Diagnostic identifiers come from section numbers.

If the change makes or reverses a decision, change `DESIGN.md` as well.

## Changing the implementation

- Write i code as the [style guide](style/README.md) says. The guide guides the code: where the code does not follow a
  rule, change the code, and where a rule is wrong, change the rule first, with its reason.
- Format i code with `i fmt`. The tests fail if a `.i` file of the repository is not formatted.
- Use i and C11. Do not write C++. Use Clang for guaranteed tail calls. Make every decision that depends only
  on types and definitions at compile time. Keep the runtime representation simple and test the generated code.
- Build with `make -j8` and run `make -j8 test` before committing. Warnings in project code are errors.
  See [the test guide](tests/README.md) for the compiler, linker and database client requirements.
- Format C sources and headers with `clang-format` using the repository's `.clang-format`.
- Make and Nix share the fixed inputs in [build-aux/sources](build-aux/sources). Update the archive digest,
  extraction rules, installed licenses and third-party notices together. Verify changes with `nix flake check`.
- Use an established C library for a standard protocol or file format. Prefer static archives. A program should
  link only the runtime objects it uses. Check the dependencies of the final executable.
- Use `@extern` on a typed binding to declare a C function. Clang checks the definition in the adjacent C file.
  Every package uses the same interface, including [std](pkgs/std). Pass text to macros as ordinary arguments.
- C functions called from i own their arguments and borrow services. Follow the [runtime guide](runtime/README.md).
- Every directory in `examples/` is a project that a newcomer can learn from: an `i.toml` file, a `README.md`, modules
  under `src` that each have one responsibility, and its output in `expected.out`. A test program in `tests/run/` is
  one file with a `.out` file. Set `I_ACCEPT=1` to update expected output, and review the difference.
- Package tests are modules whose names end with `_test`. Run them with `i test`. The full suite includes them.
- A test that starts a server uses port 0 or a port that it has found to be free. After a program that opens thousands of
  connections, wait half a minute before you test the network: the system keeps their ports for a while.
- Each project has a `README.md` that explains it. Keep it true.

## Committing

- Read the results of the tests before you commit. Do not run tests and `git push` in one command.
- i is developed in the open. Push a step to `main` when it is finished and its tests pass, and not before.

## Releasing

Raise the version in `VERSION`, push it to `main`, and once CI has passed, push the tag `v<version>` of
that commit. The release workflow builds and installs every platform again before it publishes.

## Licensing

The project is licensed under GPL-3.0-or-later. Every source file starts with an SPDX license identifier. Code that ends
up in the output of the compiler also carries the i Runtime Exception; when you move code into such a place, add the
exception to the header of the file. `THIRD-PARTY-NOTICES.md` lists the libraries that a release contains.

## Wording

Everything in the repository is written in professional English that follows the Microsoft Writing Style Guide.
