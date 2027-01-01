# i

i is a small, statically typed language built from sets and functions. Its compiler is written in i.
It translates checked programs to C and uses Clang to produce a native executable.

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
- **The standard library is an ordinary package.** Its modules bind C functions with [`@extern`](examples/interop), just as yours can.
- **`@` calls a function while the program compiles.** A macro is a function that receives and returns syntax.
  See how [two macros](examples/languages) turn strings into types and functions.
- **Files are modules.** A project has an `i.toml` file and a `src` directory. Dependencies can come from
  Git repositories, local directories or the toolchain.
- **The compiler chooses layouts and calls ahead of time.** It assigns offsets to known fields, slots to
  services and direct calls to known functions. See the [design](DESIGN.md#native-code).

## Getting started

Build from a checkout on Linux (x64 or ARM64) or macOS (Apple silicon). You need Clang, a C development
environment, GNU Make, Perl, curl, tar, gzip, bzip2 and a SHA-256 utility. On macOS install the Xcode Command
Line Tools. On Windows use a Linux distribution in WSL. The [build inputs](build-aux/sources) have pinned
versions and hashes. The first build downloads them into `bin`. A [seed compiler](compiler/seed)
written in C builds the first generation. That compiler builds `bin/i` from the same i sources.
It then builds the package manager and language server. You can start from a checkout without installing i.

```console
$ make -j8
$ bin/i run tests/run/hello.i
Hello, world
$ bin/i check examples/tour
$ bin/i run examples/tour
$ bin/i publish examples/tour -o out
$ ./out/tour
```

To start from a compatible i executable, use `make -j8 BOOTSTRAP=/path/to/i`. Pass the same setting
to `make bootstrap`, `make test` and `make install`. This [build](compiler/README.md#building-the-compiler-with-itself)
uses Clang for the generated C and skips the C seed.

Use `make install PREFIX="$HOME/.local"` to install a relocatable tree. Put `$HOME/.local/bin` on your
`PATH`. The compiler needs Clang to build programs, including those evaluated at compile time. A compiled
program runs independently of the toolchain. The [runtime guide](runtime/README.md) describes linking,
system data and database clients.

To test an archive without changing your installation, run `tools/package.sh dist` followed by
`python3 tools/check-release.py dist <platform>`. See [the test guide](tests/README.md) for platform
names and prerequisites. When installing from a native release, `install.sh` verifies the archive and
compiles a sample project before switching `~/.i/versions/current`. Run `i upgrade` to select the latest
release or `i upgrade <version>` to select a specific one.

### Nix and devenv

The flake builds the toolchain and a sample program from source on Linux (x64 or ARM64) and macOS
(Apple silicon). From a checkout, use

```console
$ nix run . -- --version
$ nix flake check
```

The checks build i from source, then rebuild it with the installed compiler and no C seed.
Both builds [compare the generated C](compiler/README.md#building-the-compiler-with-itself).
The final check compares every file in the two installations.
When using the overlay, `pkgs.i-lang.override { bootstrapCompiler = previous; }` selects
a compatible i package as the starting compiler.

With [devenv](https://devenv.sh), add the following input and import to `devenv.yaml`.

```yaml
inputs:
  i:
    url: github:nmnmcc/i
    flake: false
imports:
  - i/nix/devenv
```

Enable i in `devenv.nix`.

```nix
{
  languages.i.enable = true;
}
```

The shell provides `i`, Git and pkg-config. Use `devenv update i` to update the compiler. To format the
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
      # Use the toolchain in a development shell.
      devShells.x86_64-linux.default = pkgs.mkShell {
        packages = [ pkgs.i-lang pkgs.git ];
      };

      # 'nix build': the program of the project beside this file.
      packages.x86_64-linux.default = pkgs.buildIProgram {
        pname = "hello";
        version = "1.0.0";
        src = ./.;
        # For Git dependencies, start with pkgs.lib.fakeHash and use the hash from the first build.
        depsHash = null;
      };
    };
}
```

The builder installs the executable in `$out/bin`. It fetches locked Git packages in a separate derivation.
Programs built against the libraries of a Nix store can retain references to that store. Update the flake
input to update the toolchain.

## Development

`make -j8 bootstrap` compares the C that successive generations emit for the compiler.
`make -j8 test` includes this check and runs the native suite. It needs Python 3, Git, pkg-config and the development files of
libpq and MariaDB Connector/C. The [tests](tests/README.md) include executable specification examples,
the language server, all bundled packages, sample programs and process-level checks. Use
`bin/i test pkgs/std` for the standard library alone.

## Documentation

| Read | For |
|---|---|
| [`examples/`](examples) | projects to learn from, starting with [`tour`](examples/tour) |
| [`pkgs/`](pkgs) | the packages that come with the toolchain, such as the standard library [`std`](pkgs/std) |
| [`tools/pm`](tools/pm) | the package manager |
| [`tools/ilsp`](tools/ilsp) | how the editor checks a project and indexes names |
| [`SPEC.md`](SPEC.md) | the specification |
| [`DESIGN.md`](DESIGN.md) | why i is as it is, and what was decided against |
| [`style/`](style/README.md) | how to write i code, modeled on the Go Style Guide |
| [`ROADMAP.md`](ROADMAP.md) | what exists, and what comes next |
| [Compiler](compiler/README.md) | commands, build stages and the language server |
| [Runtime](runtime/README.md) | representation, ownership and linking |
| [Tests](tests/README.md) | running and extending the suite |
| [`editors/vscode`](editors/vscode) | the Visual Studio Code extension, a client of `i lsp` |
| [`AGENTS.md`](AGENTS.md) | how to contribute |

## Current scope

The compiler targets Linux and macOS. Use a [C companion](examples/interop) for a native library.
Read the [known limits](ROADMAP.md#known-limits) before moving an existing project.

## License

i is free software: you can redistribute it and/or modify it under the terms of the
[GNU General Public License](LICENSE) as published by the Free Software Foundation, either version 3 of the License,
or (at your option) any later version. It is distributed in the hope that it will be useful, but without any
warranty; without even the implied warranty of merchantability or fitness for a particular purpose.

**Your programs are yours.** The [i Runtime Exception](RUNTIME-EXCEPTION) is an additional permission: the programs
that you write and compile, including the parts of i that end up in them, can be distributed under terms of your
choice. Changes that you make to those parts of i remain free software.
