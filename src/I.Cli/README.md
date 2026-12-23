# I.Cli: the command line

[`Program.fs`](Program.fs) is deliberately thin. It declares the arguments as F#
unions for [Argu](https://fsprojects.github.io/Argu/), calls the [compiler](../I.Compiler/README.md), and reports
what happened.

```
i <command> [options] [<file> | <directory>]

run      compile into memory and execute
build    write an assembly that 'dotnet' can run
publish  write a native executable that runs without .NET
check    type check only
types    print the type of each top-level definition
fmt      write source files in their one layout
lsp      serve an editor
```

`build` and `run` accept `--release`, as the configurations of .NET do. Without it, a runtime error lists the places
in the source that it passed. With it, the JIT optimizes the program, which is up to twice as fast and names fewer
places.

A file is a whole program. A directory, or an `i.toml` file, names a project: the `i.toml` file, and the modules under
`src`. Without an argument, the command works on the project in the current directory. See
[`examples/packages`](../../examples/packages).

```toml
name = "game"

[dependencies]
shapes = { path = "shapes" }        # another project

[references]
assemblies = ["lib/Library.dll"]    # .NET assemblies

[packages]
"Newtonsoft.Json" = "13.0.3"        # NuGet packages
```

In a project, `build` and `run` use MSBuild, so that NuGet restores the packages. [`Build.fs`](Build.fs) generates
`obj/<name>.iproj` from `i.toml`; its `CoreCompile` target calls the compiler. Do not edit the generated file. This
requires the .NET SDK, which `i` does not install. A single file is compiled without MSBuild.

`run` runs a single file in the process of `i`. For a project it replaces `i` with the program that was built, where
the system can, so that a signal that is sent to `i`, such as by a service manager, reaches the program.

MSBuild keeps only the first line of each error of a compiler that it runs. So the compiler also writes its errors to
`obj/diagnostics.txt`, and when a build fails, `i` shows that file. A project and a single file report errors alike.

## Layout

`i fmt` writes i source in one layout, as [gofmt](https://go.dev/blog/gofmt) does for Go. It has no options that
change the layout. `i fmt` rewrites the `.i` files under the current directory, or under the files and directories
that you name, and lists the ones that changed. `i fmt --check` changes nothing and exits with status 1 if a file is
not formatted, for continuous integration. `i fmt -` formats standard input.

```console
$ i fmt
src/main.i
```

You choose where a long line breaks, and so whether a set, a block, a pipeline, or a chain of branches stands on one
line. The formatter decides everything else.

Where lines start:

| Rule |
|---|
| Imports and exports are written one item to a line, with a `,` after the last, and a blank line follows each group. Imports are sorted by path, and the names in `( ) =` by name; blank lines in the group of imports separate runs that are sorted on their own |
| A set or a list `( )` or `[ ]` is on one line, or has each item on its own line and a `,` after the last |
| A block `{ }` is on one line, or starts after `{` and ends with `}` on its own line |
| Each statement has its own line. A `;` remains only where a line break would not end the statement |
| The steps `\|>` of a pipeline all start lines, or none does, and so do the branches `&` of a chain. A chain whose branches start lines begins on a line of its own after `=`, and after `\|>` on the same line |
| A top-level definition that takes more than one line has a blank line before and after it |

Where lines stand:

| Rule |
|---|
| One tab for each level of brackets; brackets that one line opens indent once |
| A line that continues an expression is indented once more |
| Spaces put the `(` of each branch below that of the first, so `&` under `\|>` is indented by one space |
| Operators, `=`, `:`, and arrows have a space on each side; nothing stands between a function and `(` |
| In a set or a list with one item to a line, the `=` and the `:` of neighboring lines align |
| Comments at the ends of neighboring lines align, with spaces |
| At most one blank line stands between lines, and none at the ends of a bracket |

```i
(
	std/arrays,
	(#None, #Some, Option) = std/options,
)

(
	area,
	find,
)

#Circle = (radius = Float)
#Square = (side = Float)

area =
	  (#Circle(radius = r)) { 3.14 * r * r }
	& (#Square(side = s)) { s * s }

find = (items : Array[Int], wanted : Int) -> Option[Int] {
	arrays.find_index(items, (item : Int) { item == wanted })
	|> (#None()) { #None() }
	 & (#Some(index)) {
		#Some(index + 1)
	 }
}
```

The formatter does not add or remove parentheses, and does not break long lines. Foreign regions are kept as they are
written. [`Format.fs`](../I.Compiler/Format.fs) works on tokens, because the syntax tree has no comments, and it
refuses to write a result in which the tokens, the ends of the statements, the comments, or the foreign regions differ
from the source.

The language server formats on request, and the Visual Studio Code extension formats on save. The compiler accepts
any layout.

## Native executables

`i publish` compiles a program with [Native AOT](https://learn.microsoft.com/dotnet/core/deploying/native-aot/) to
one file in `publish/` that runs without .NET. [`Publish.fs`](Publish.fs) takes the assemblies that `i build` writes
and lets MSBuild compile them for the platform of the .NET SDK. It needs the
[C compiler and linker of the platform](https://aka.ms/nativeaot-prerequisites). On macOS those are the Command Line
Tools of Xcode, which the `devenv` shell of this repository uses because it does not add the Apple SDK of Nix.

Measured on an Apple M5 Pro, median of 15 runs:

| Program | `dotnet` | Native | Size of the native file |
|---|---|---|---|
| Print one line | 27 ms | 5 ms | 3.8 MB |
| [`examples/raytracer`](../../examples/raytracer) | 406 ms | 180 ms | 4.0 MB |
| [`tests/run/library.i`](../../tests/run/library.i) | 490 ms | 469 ms | 4.3 MB |

A native executable behaves as the program that `dotnet` runs, with two exceptions:

- An unhandled error names the functions that it passed, not lines, because the source positions are not there at
  run time.
- F# `printf` functions fail when a value is not a string, because FSharp.Core generates code for such calls at run
  time. `i publish` warns about them. An interpolated string, such as `$"%d{n}"`, works.

A .NET assembly or NuGet package that a program uses must itself be compatible with Native AOT. MSBuild warns about
one that is not.

## The language server

`i lsp` serves editors with the Language Server Protocol on standard input and output.
[`LanguageServer.fs`](LanguageServer.fs) checks the program on every change. In i code it answers from the compiler;
in a region it asks the language of the region through `ILanguageService`. It reports one error at a time, because the
compiler stops at the first.

## Commands are prefixes of one pipeline

| Command | Parse | Expand | Check | Emit | Run |
|---|---|---|---|---|---|
| `check`, `types` | yes | yes | yes | | |
| `build` | yes | yes | yes | yes | |
| `run` | yes | yes | yes | yes | yes |

"Expand" runs macros, so even `check` executes code from the program. Do not check source that you would not run.

`types` is the best way to learn the language: write a function without annotations, and ask what it is.

`run` does not start a second process. It loads the image with `Assembly.Load` and invokes its entry point. `build`
writes the same image, copies the runtime and `FSharp.Core` beside it, and adds a `runtimeconfig.json`:

```console
$ i build hello.i -o out
out/hello.dll
$ dotnet out/hello.dll
Hello, world
```

## Diagnostics

```
missing.i(7,7): error I0407: The patterns are not exhaustive. Missing: (#Triangle(base = _)).
    	s |> (#Circle(radius = r)) { 3.14 * r * r } & (#Square(side = a)) { a * a }
    	     ^
```

The first line has the form that MSBuild and most editors already recognize, so no plug-in is needed to jump to the
location. The number is the rule: `I0407` is [Section 4.7](../../SPEC.md) of the specification. The compiler stops
at the first error.

## Exit status

| Status | Meaning |
|---|---|
| 0 | success |
| 1 | the program has errors |
| 2 | the command line or a file is wrong |
| 134 | the program stopped with an unhandled error |

With `run`, a `main` that returns an `Int` chooses the status itself. An unhandled error lists where it happened:

```
Unhandled error: Attempted to divide by zero.
    at game.i(2,2)
    at game.i(6,2)
```

## The stack

Both the compiler and compiled programs run on threads with 256 MB stacks. The parser and checker are recursive
descent over the tree, and i programs repeat by recursion. Tail calls use no stack; other recursion, such as
`1 + depth(rest)`, does, and this gives it room for hundreds of thousands of frames or more.
