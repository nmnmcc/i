# i

A small, statically typed language for .NET, in which a program is sets and functions.

```i
#Circle = (radius = Float)
#Square = (side = Float)

area =
	  (#Circle(radius)) { 3.14 * radius * radius }
	& (#Square(side)) { side * side }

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

`i` needs the [.NET 11 SDK](https://dotnet.microsoft.com/download/dotnet/11.0). Install it, and then install `i` on
Linux or macOS:

```console
$ curl -fsSL https://github.com/nmnmcc/i/releases/latest/download/install.sh | bash
```

Or on Windows, in PowerShell:

```console
> irm https://github.com/nmnmcc/i/releases/latest/download/install.ps1 | iex
```

The installer puts `i` into your home directory, without root, and links it to your .NET SDK; without an SDK, it stops
and says where to get it. `i upgrade` installs the latest version, and `i upgrade 0.1.0` a given one. On Linux, .NET
needs ICU (`libicu`, or `icu-libs` on Alpine). `i publish` needs the
[tools to link a native executable](src/I.Cli/README.md#native-executables), and packages of git repositories need git.
To remove `i`, delete `~/.i` and `~/.local/bin/i`; on Windows, run `cmd /c rmdir %USERPROFILE%\.i\dotnet`, which
removes the link and not the SDK, then delete `%USERPROFILE%\.i` and take its directory out of your `PATH`.

### Nix and devenv

On Linux (x64 and Arm64), and on macOS with Apple silicon, Nix provides `i` with its .NET SDK. It builds `i` from source,
which takes a few minutes the first time.

```console
$ nix run github:nmnmcc/i -- --version
$ nix profile add github:nmnmcc/i
```

With [devenv](https://devenv.sh), add `i` to `devenv.yaml`:

```yaml
inputs:
  i:
    url: github:nmnmcc/i
    flake: false
imports:
  - i/nix/devenv
```

and enable it in `devenv.nix`:

```nix
{
  languages.i.enable = true;
}
```

The shell then has `i`, git, and on Linux what `i publish` links with. `devenv update i` takes a newer `i`. To format the
files of `i` that each commit changes, add `git-hooks.hooks.i-fmt.enable = true;`, after
`devenv inputs add git-hooks github:cachix/git-hooks.nix --follows nixpkgs`.

A flake takes the overlay, in which `i-lang` is the toolchain and `buildIProgram` builds a project, as `buildGoModule`
builds one of Go:

```nix
{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  inputs.i.url = "github:nmnmcc/i";
  inputs.i.inputs.nixpkgs.follows = "nixpkgs";

  outputs =
    { nixpkgs, i, ... }:
    let
      pkgs = nixpkgs.legacyPackages.x86_64-linux.extend i.overlays.default;
    in
    {
      # 'nix develop': i, git, and zlib, which 'i publish' links with.
      devShells.x86_64-linux.default = pkgs.mkShell {
        packages = [ pkgs.i-lang pkgs.git ];
        buildInputs = [ pkgs.zlib ];
      };

      # 'nix build': the program of the project beside this file.
      packages.x86_64-linux.default = pkgs.buildIProgram {
        pname = "hello";
        version = "1.0.0";
        src = ./.;
        # The hash of what the project depends on, or null if it depends on nothing. With a dependency, set
        # pkgs.lib.fakeHash, build, and take the hash that the error names.
        depsHash = null;
      };
    };
}
```

A program that `buildIProgram` builds runs on the .NET of Nix. A native program that `i publish` links in a Nix shell
uses the libraries of the Nix store, so publish outside Nix for other machines. Visual Studio Code finds the `i` of a
shell that it loads, such as with the direnv extension. `i upgrade` does not update an `i` of Nix: update it as you
added it.

### From a clone of the repository

With [devenv](https://devenv.sh):

```console
$ devenv shell
$ i run examples/tour
```

Or with the .NET 11 SDK alone:

```console
$ dotnet run --project src/I.Cli -c Release -- run examples/tour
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
| [`style/`](style/README.md) | how to write i code, modeled on the Go Style Guide |
| [`ROADMAP.md`](ROADMAP.md) | what exists, and what comes next |
| [`src/README.md`](src/README.md) | how the implementation works, written to be learned from |
| [`editors/vscode`](editors/vscode) | the Visual Studio Code extension, a client of `i lsp` |
| [`AGENTS.md`](AGENTS.md) | how to contribute |

## Limitations

- Values are boxed. i is meant to be fast enough, not the fastest.
- A call of a function value, or of a function that can wait, costs more than a plain .NET call.
- There is no registry of packages of i.
- A set with labels crosses to .NET only if its type has a name.

## License

i is free software: you can redistribute it and/or modify it under the terms of the
[GNU General Public License](LICENSE) as published by the Free Software Foundation, either version 3 of the License,
or (at your option) any later version. It is distributed in the hope that it will be useful, but without any
warranty; without even the implied warranty of merchantability or fitness for a particular purpose.

**Your programs are yours.** The [i Runtime Exception](RUNTIME-EXCEPTION) is an additional permission: the programs
that you write and compile, including the parts of i that end up in them, can be distributed under terms of your
choice. Changes that you make to those parts of i remain free software.
