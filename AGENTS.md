# Working on i

## Principles

- **Simplicity first.** Prefer removing a concept to adding one. A feature that can be a library function is one.
- **Measure.** State performance claims with the numbers that support them.
- **Be exact.** Report what works, what does not, and what was not tried.
- **Read the source of truth.** The specification defines behavior; the code and the tests must agree with it.

## Changing the language

A change to the language changes three things together:

1. the rule in `SPEC.md`,
2. an accepted and a rejected example in `tests/cases.txt`,
3. the implementation.

The test suite fails if a rule has no examples. Diagnostic identifiers come from section numbers.

## Changing the implementation

- Format i code with `i fmt`. The tests fail if a `.i` file of the repository is not formatted.
- `dotnet test` must pass. Warnings are errors. The tests of `i publish` are skipped where the C compiler and linker
  of the platform are missing; change the compiler, the runtime, or the standard library with them present.
- Use an established library of the .NET and F# ecosystem before you write your own. The compiler uses FParsec and
  Tomlyn, the languages of foreign regions use Roslyn and FSharp.Compiler.Service, the command line uses Argu and StreamJsonRpc, and the
  tests use xunit and ILVerify.
- `I.Compiler` does not reference the compiler of a foreign language: C# and F# implement `ILanguage`. Every other language of a
  region is a function that is written in i.
- The packages in `pkgs/` come with the toolchain. They are ordinary packages: the toolchain gives none of them a
  private mechanism. `std`, the standard library, reaches .NET only through foreign regions, and every public function
  has a comment. See [`pkgs/README.md`](pkgs/README.md).
- `I.Runtime` depends only on .NET and `FSharp.Core`, because it ships with users' programs.
- Every directory in `examples/` is a project that a newcomer can learn from: an `i.toml` file, a `README.md`, modules
  under `src` that each have one responsibility, and its output in `expected.out`. A test program in `tests/run/` is
  one file with a `.out` file. Set `I_ACCEPT=1` to update expected output, and review the difference.
- The tests of a package are its modules whose names end with `_test`. Run them with `i test`; `dotnet test` includes
  them.
- Each project has a `README.md` that explains it. Keep it true.

## Licensing

The project is licensed under GPL-3.0-or-later. Every source file starts with an SPDX license identifier. Code that ends up in the output of the compiler also carries the i Runtime Exception; when you move code
into such a place, add the exception to the header of the file.

## Wording

Everything in the repository is written in professional English that follows the Microsoft Writing Style Guide and
.NET terminology.
