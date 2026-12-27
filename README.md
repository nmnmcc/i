# i

A small, statically typed language for .NET, in which a program is sets and functions.

```i
#Circle = (radius = Float)
#Square = (side = Float)

area = (#Circle(radius = r)) { 3.14 * r * r } & (#Square(side = s)) { s * s }

main = () {
	print(show(area(#Circle(radius = 1.0))))
}
```

- **Types are sets of values.** A literal is a type, so `"GET" | "POST"` is one, unions need no declaration, and
  missing cases are reported by name. `A & B` and `A - B` are types as well: `ratio = (part : Int, whole : Int - 0)`
  cannot be called with a zero. `Data` has every value without functions, and only data can be compared.
- **A call passes one set**, by position or by name, and a parameter can have a default:
  `connect = (host : String, port : Int = 80) { ... }` is called as `connect(port = 443, host = "example.com")`. A function
  can also take labels that it does not know, as `log.info("connected", user = 3)` does.
- **Functions state what they need.** Dependencies, failures, and effects such as reading a file or the time are
  inferred and checked, so a test provides its own console, files, or clock. See [`std`](pkgs/std#effects).
- **One primitive suspends a function.** Generators, scripts, and asynchronous code are libraries.
- **The standard library has no privileges.** [`std`](pkgs/std) is i and C#, written as you would write them.
- **`@` calls a function earlier**, while the program compiles: `small = @primes(1000)` is a constant. A macro is such a
  function that takes and returns syntax.
- **C#, F#, HTML, and your own languages can be written inline**, after a divider line. A language is a function, and those that
  come with i are no exception. See [`examples/interop`](examples/interop) and [`examples/languages`](examples/languages).
- **Files are modules.** A project is an `i.toml` file and a `src` directory.
- **Packages** of NuGet, of git repositories, of directories, and of the toolchain stand in one table of `i.toml`, with
  versions as npm writes them. `i add` writes them, and a lock file records what is built. The
  [package manager](tools/pm) is written in i.
- **Native executables.** `i publish` compiles a program with [Native AOT](src/I.Cli/README.md#native-executables)
  to one file of a few megabytes that runs without .NET.
- **One spelling for names.** Values are `snake_case` and types are `PascalCase`. Names are respelled at the boundary
  with C# and F#, where the i functions are members of `I`.
- **No keywords.**
- **One layout.** `i fmt` writes it, and there is nothing to configure. As in Go, tabs indent and spaces align.

This is a redesign of the original i, implemented in F# as the step before self-hosting. It is experimental.

## Getting started

With [devenv](https://devenv.sh):

```console
$ devenv shell
$ i run examples/tour
```

With the .NET 11 SDK alone:

```console
$ dotnet run --project src/I.Cli -c Release -- run examples/tour
```

To install `i` as a .NET tool, compiled ahead of time so that it starts faster:

```console
$ dotnet pack src/I.Cli -c Release -p:IRelease=true -o out/packages
$ dotnet tool install --global ilang --add-source out/packages
$ i run examples/tour
```

Run the tests with `dotnet test`. They include those of the packages, which `i test pkgs/std` runs alone.

## Documentation

| Read | For |
|---|---|
| [`examples/`](examples) | projects to learn from, starting with [`tour`](examples/tour) |
| [`pkgs/`](pkgs) | the packages that come with the toolchain, such as the standard library [`std`](pkgs/std) |
| [`tools/pm`](tools/pm) | the package manager, the first large program that is written in i |
| [`SPEC.md`](SPEC.md) | the specification |
| [`DESIGN.md`](DESIGN.md) | why i is as it is, and what was decided against |
| [`ROADMAP.md`](ROADMAP.md) | what exists, and what comes next |
| [`src/README.md`](src/README.md) | how the implementation works, written to be learned from |
| [`editors/vscode`](editors/vscode) | the Visual Studio Code extension, a client of `i lsp` |
| [`AGENTS.md`](AGENTS.md) | how to contribute |

## Limitations

- Values are boxed. i is meant to be fast enough, not the fastest.
- A call of a function value, or of a function that can wait, costs more than a plain .NET call.
- There is no registry of packages of i, and `i list` and `i why`, which show what a build takes and why, are not there
  yet.
- A set with labels crosses to .NET only if its type has a name.

## License

i is free software: you can redistribute it and/or modify it under the terms of the
[GNU General Public License](LICENSE) as published by the Free Software Foundation, either version 3 of the License,
or (at your option) any later version. It is distributed in the hope that it will be useful, but without any
warranty; without even the implied warranty of merchantability or fitness for a particular purpose.

**Your programs are yours.** The [i Runtime Exception](RUNTIME-EXCEPTION) is an additional permission: the programs
that you write and compile, including the parts of i that end up in them, can be distributed under terms of your
choice. Changes that you make to those parts of i remain free software.
