# Working on i

## Principles

- **Simplicity first.** Prefer removing a concept to adding one. A feature that can be a library function is one. Choose
  the data structures first: with the right ones, special cases disappear.
- **Measure.** State performance claims with the numbers that support them. Write the simple version, measure it, and only
  then make it faster. i has to be fast enough, not the fastest.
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
- `dotnet test` must pass. Warnings are errors. The tests of `i publish` are skipped where the C compiler and linker
  of the platform are missing; change the compiler, the runtime, or the standard library with them present.
- Nix builds the toolchain from the sources in [`nix/`](nix). After a change of its NuGet packages, write
  `nix/deps.json` again, as `nix/package.nix` says.
- Use an established library of the .NET and F# ecosystem before you write your own. The compiler uses FParsec and
  Tomlyn, the languages of foreign regions use Roslyn and FSharp.Compiler.Service, the command line uses Argu and StreamJsonRpc, and the
  tests use xunit and ILVerify.
- `I.Compiler` does not reference the compiler of a foreign language: C# and F# implement `ILanguage`. Every other language of a
  region is a function that is written in i.
- The packages in `pkgs/` come with the toolchain. They are ordinary packages: the toolchain gives none of them a
  private mechanism. `std`, the standard library, reaches .NET only through foreign regions. See
  [`pkgs/README.md`](pkgs/README.md).
- `I.Runtime` depends only on .NET and `FSharp.Core`, because it ships with users' programs.
- Every directory in `examples/` is a project that a newcomer can learn from: an `i.toml` file, a `README.md`, modules
  under `src` that each have one responsibility, and its output in `expected.out`. A test program in `tests/run/` is
  one file with a `.out` file. Set `I_ACCEPT=1` to update expected output, and review the difference.
- The tests of a package are its modules whose names end with `_test`. Run them with `i test`; `dotnet test` includes
  them.
- Do not work around a defect of .NET. Add it to the known limits, with a link to its report, and let no test depend on
  what it prevents.
- A test that starts a server uses port 0 or a port that it has found to be free. After a program that opens thousands of
  connections, wait half a minute before you test the network: the system keeps their ports for a while.
- Each project has a `README.md` that explains it. Keep it true.

## Committing

- Read the results of the tests before you commit. Do not run tests and `git push` in one command.
- i is developed in the open. Push a step to `main` when it is finished and its tests pass, and not before.

## Releasing

Raise the `<Version>` in `src/I.Cli/I.Cli.fsproj`, push it to `main`, and once CI has passed, push the tag `v<version>` of
that commit. The release workflow builds and installs every platform again before it publishes.

## Licensing

The project is licensed under GPL-3.0-or-later. Every source file starts with an SPDX license identifier. Code that ends
up in the output of the compiler also carries the i Runtime Exception; when you move code into such a place, add the
exception to the header of the file. `THIRD-PARTY-NOTICES.md` lists the libraries that a release contains.

## Wording

Everything in the repository is written in professional English that follows the Microsoft Writing Style Guide and
.NET terminology.
