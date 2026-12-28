# I.Cli: the command line

[`Program.fs`](Program.fs) is deliberately thin. It declares the arguments as F#
unions for [Argu](https://fsprojects.github.io/Argu/), calls the [compiler](../I.Compiler/README.md), and reports
what happened.

```
i <command> [options] [<file> | <directory>]

run      compile into memory and execute
build    write an assembly that 'dotnet' can run
publish  write a native executable that runs without .NET
test     run the tests of a project
check    type check only
types    print the type of each top-level definition
fmt      write source files in their one layout
lsp      serve an editor
lock     choose versions for what i.toml asks, record them in i.lock, and fetch them
fetch    fetch the packages that i.lock records
add      add dependencies to i.toml, and lock
remove   take dependencies out of i.toml, and lock
update   take the newest versions that i.toml allows
list     list the packages that the build takes
why      show what brings a package into the build
upgrade  install the latest version of i, or a given one
```

The last eight, the commands of packages and `upgrade`, are those of the [package manager](../../tools/pm/README.md), a program of i
that lies in `pm` beside the command line. [`Packages.fs`](Packages.fs) runs it, also when a build or the editor finds
that the cache lacks a package of the lock.

`build` and `run` accept `--release`, as the configurations of .NET do. Without it, a runtime error lists the places
in the source that it passed. With it, the JIT optimizes the program, which is up to twice as fast and names fewer
places.

A file is a whole program. A directory, or an `i.toml` file, names a project: the `i.toml` file, and the modules under
`src`. Without an argument, the command works on the project in the current directory. See
[`examples/packages`](../../examples/packages).

```toml
name = "game"

[dependencies]
shapes = { path = "shapes" }                    # another project
postgresql = { toolchain = true }               # a package that comes with the toolchain
"Newtonsoft.Json" = "^13.0.3"                   # a NuGet package
colors = { git = "https://example.com/colors", version = "^1.0.0" }   # a package of a git repository
Library = { assembly = "lib/Library.dll" }      # a .NET assembly
```

In a project, `build` and `run` use MSBuild, so that NuGet restores the packages. `check`, `types`, and `lsp` ask it for
them only when a project has packages that were not restored yet. [`Build.fs`](Build.fs) generates
`obj/<name>.iproj` from `i.toml`; its `CoreCompile` target calls the compiler. Do not edit the generated file. This
requires the .NET SDK. Everything that `i` starts runs on the .NET that runs `i`, which need not be on the path
([`DotNet.fs`](DotNet.fs)). A single file is compiled without MSBuild. Where the project has a
`packages.lock.json`, NuGet restores what it records, and a build fails where `i.toml` asks for something else; `i lock`
writes it anew.

`run` runs a single file in the process of `i`. For a project it replaces `i` with the program that was built, where
the system can, so that a signal that is sent to `i`, such as by a service manager, reaches the program.

MSBuild takes a second or more to find that nothing has changed. So `i` writes what a build was made of, and the files
that it made, to `obj/build.stamp`, and starts MSBuild only when one of them differs: the toolchain, the configuration,
the output directory, the sources of the project and of its packages, the packages and assemblies that they ask for, or
a file that was built. A file that a call of `@` has read [SPEC 7.1] is a part of the program as well: the compiler
writes a digest of each beside the assembly in `obj`, and `i` compares them. It is what the files hold that counts, and
not when they were written.

Two builds of one project take turns, because each replaces files that the other is about to read. The second one says that
it waits.

MSBuild keeps only the first line of each error of a compiler that it runs. So the compiler also writes its errors to
`obj/diagnostics.txt`, and when a build fails, `i` shows that file. A project and a single file report errors alike.

## Tests

`i test` runs the tests of a project, which are the functions that its test modules export: the files under `src` whose
names end with `_test`, such as `src/lending_test.i` beside `src/lending.i` [SPEC 5.7]. The other commands leave these
modules out, except `i check`, which checks them as well.

```i
(
	(#Lent) = library/lending,
	(prepare) = library/tables,
)

(
	a_book_is_lent_to_one_member,
)

a_book_is_lent_to_one_member = () {
	sqlite.memory(() {
		prepare()
		...
		testing.equal(testing.raises(() { lending.lend(1, 2, 14) }), #Lent(book = 1, to = "Grace"))
	})
}
```

```console
$ i test
failed library/lending_test/a_book_is_lent_to_one_member (0.048s)
    Expected #Lent(book = 1, to = "Grace"), but got #Lent(book = 1, to = "Ada").
    at src/lending_test.i(34,16)
    at src/lending_test.i(20,12)
    at src/lending_test.i(31,9)
7 passed, 1 failed (0.070s)
```

A test is an ordinary function. It says what it needs, and [`std/testing`](../../pkgs/std#testing) gives each test
services of its own, so all tests run at the same time. A module that is not a test module exports what its tests are
to reach. What only the package uses can be in a module of its own, from which the public module exports a part, as in
[`examples/packages`](../../examples/packages).

| Option | Meaning |
|---|---|
| `--filter <text>` | run only the tests whose name contains the text |
| `--verbose` | also report the tests that pass or are skipped |
| `--timeout <seconds>` | how long a test can run, 60 seconds if it is not given |
| `--bench` | measure the [benchmarks](../../pkgs/std#testing), one test at a time and without a limit, as a release build |
| `--fresh` | run every test, also one [whose result is known](#results-that-are-kept) |
| `--watch` | run the tests [again after each change](#watching) |
| `--coverage` | report the statements of the package that [no test has reached](#coverage) |
| `--update` | write the [snapshots](../../pkgs/std#testing) with which the tests compare |
| `--seed <number>` | give the tests other random numbers than usual, so that a property is tried with other values |
| `--json` | report each test as a line of JSON, and then the totals |
| `--native` | run the tests as a [native executable](#native-executables) |

The exit status is 1 if a test fails. The compiler turns the tests into a program that calls `main` of `std/testing`
with them, as Go generates a `main` for its tests, and MSBuild builds it in `obj/test`. The tests run in the directory of
the project, wherever `i test` is called.

### Results that are kept

A test that has passed does not run again until something changes on which it depends:

```console
$ i test examples/library
13 passed (0.162s)
$ i test examples/library
13 passed, all cached (0.051s)
```

As with `go test`, a result holds as long as these are the same:

- the code of the module of the test, and of every module on which it depends, with the files that calls of `@` in them
  have read;
- the compiler, the runtime, the version of .NET, the assemblies that the project references, and the kind of the build;
- the number of `--seed`;
- every file of the project that the test has read, looked for, or listed, and every environment variable that it has
  read, through the services that [`real`](../../pkgs/std#testing) gives it. A snapshot is such a file.

So a change of one module runs only the tests that can notice it. A test that has failed or was skipped runs every time,
and so does one that needed longer than `--timeout` allows. `--bench`, `--coverage`, and `--update` run every test,
because of what it does while it runs. The results are in `obj/test`, by the name of each test, with a digest of each
answer and not the answer itself.

What a test learns in another way is not noticed: over the network, from the real clock, from a file outside of the
project, or in a foreign region that is marked `pure` and is not. After a change there, use `--fresh`. A test that needs
`#Foreign` runs every time.

The 723 tests of `std` take 2.8 s on an M5 Pro when they run, and 0.07 s when nothing has changed.

### Watching

`i test --watch` runs the tests, and again after each change of a source of the package or of those on which it depends, or
of a file that a call of `@` has read, until Ctrl+C is pressed. A change during a run ends that run. The compiler stays in memory, so the result of a change to
`examples/library` is there after 1.0 s on an M5 Pro, instead of 3.1 s. It is most useful with `--filter`.

Every run reports all of the tests, and runs those that [the change concerns](#results-that-are-kept).

### Coverage

```console
$ i test examples/library --coverage
Statements that no test has reached:
    src/main.i: 14-92
46.3% of the statements were reached, 57 of 123
13 passed (0.154s)
```

A statement is a line of a block, and the value of each branch, also of a branch that stands in one line with others. The
right operand of `&&` and `||` is one, because it is computed only if the left one does not decide. A definition of a
function or a type does nothing where it stands, so it is none, and neither is the code of a foreign region. What a macro
runs while the program is compiled counts as reached.

`i test --coverage` also writes `obj/test/coverage.lcov`, in the format that editors and services for code reviews read.
A debug build of the tests always notes what runs, which costs one write to memory for each statement, so the option
needs no build of its own. A release build notes nothing.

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
	std/collections/arrays,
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

## Releases

`tools/package.sh <directory>` builds a release: for each platform, an archive of the command line compiled ahead of time
(ReadyToRun), the package manager, and the bundled packages; the installers; and the checksums and the version. CI builds
every platform on each push, and installs each on a machine of its platform with
[`tools/check-install.sh`](../../tools/check-install.sh) or [`check-install.ps1`](../../tools/check-install.ps1). Pushing
a tag `v<version>`, with the `<Version>` of [`I.Cli.fsproj`](I.Cli.fsproj), publishes the release on GitHub.

[`install.sh`](../../install.sh) and [`install.ps1`](../../install.ps1) put a release in `~/.i`:

```
versions/<version>   each installed version; 'current' is a link to the one that runs
dotnet               a link to the .NET SDK of the computer
packages             the cache of packages of git repositories
```

The installer does not install the SDK: without one, it installs nothing and names where Microsoft offers it.

The command finds .NET at `../../dotnet` first, which the build writes into it (`AppHostRelativeDotNet`), then where
`DOTNET_ROOT` and the system say. The installer switches `current` only after the new version has built and run a
program, and keeps the version before, because a language server can still run from it. `i upgrade` runs the installer of
the latest release, so that files are put in place in one way. The releases are not signed: the installer checks each
archive against the checksums of its release.

## Native executables

`i publish` compiles a program with [Native AOT](https://learn.microsoft.com/dotnet/core/deploying/native-aot/) to
one file in `publish/` that runs without .NET. [`Publish.fs`](Publish.fs) takes the assemblies that `i build` writes
and lets MSBuild compile them for the platform of the .NET SDK. It needs the
[C compiler and linker of the platform](https://aka.ms/nativeaot-prerequisites). On macOS those are the Command Line
Tools of Xcode, which the `devenv` shell of this repository uses because it does not add the Apple SDK of Nix.

Measured on an Apple M5 Pro, median of 15 runs:

| Program | `dotnet` | Native | Size of the native file |
|---|---|---|---|
| Print one line | 32 ms | 6 ms | 4.6 MB |
| [`examples/raytracer`](../../examples/raytracer) | 472 ms | 241 ms | 4.9 MB |
| The tests of [`pkgs/std`](../../pkgs/std) | 576 ms | 352 ms | 22 MB |

A native executable behaves as the program that `dotnet` runs, with two exceptions:

- An unhandled error names the functions that it passed, not lines, because the source positions are not there at
  run time.
- F# `printf` functions fail when a value is not a string, because FSharp.Core generates code for such calls at run
  time. `i publish` warns about them. An interpolated string, such as `$"%d{n}"`, works.

A .NET assembly or NuGet package that a program uses must itself be compatible with Native AOT. MSBuild warns about
one that is not.

## The language server

`i lsp` serves editors with the Language Server Protocol on standard input and output. In i code it answers from the
compiler; in a region it asks the language of the region through `ILanguageService`.

| File | What it does |
|---|---|
| [`Workspace.fs`](Workspace.fs) | finds the programs that a file is part of, and analyzes them with the text of the editor |
| [`Editor.fs`](Editor.fs) | says what a name means, and where it is defined and used, and changes it everywhere |
| [`Completion.fs`](Completion.fs) | says what can be written at a place, and what makes an error go away |
| [`LanguageServer.fs`](LanguageServer.fs) | puts the answers into the form of the protocol |

The first three know nothing of the protocol. Three decisions keep them simple:

- **Nothing is cached but what the compiler has analyzed.** Each question reads the project from the disk again, which
  takes 1 to 3 ms, so there is no copy that can be out of date.
- **A change is tried before it is offered.** Completion puts a name at the cursor and asks the checker what it sees
  there. Rename analyzes the program with the new name, and refuses if there is an error or if any name means
  something else than before.
- **One thread owns all state.** Requests wait in a queue. Checking the whole program waits for a pause of 150 ms in the
  typing, and gives way to a request.

Measured on an M5 Pro with [`examples/library`](../../examples/library): the first answer after 1.3 s, or 3.9 s if the
regions of the program are not compiled yet, the errors of a change after 0.2 s, of which 0.15 s is the pause,
completion in 30 to 130 ms, and hover and go to definition in 3 to 5 ms. In [`pkgs/std`](../../pkgs/std), a change of
`std/collections/arrays`, on which most modules depend, shows its errors after 1.3 s.

## Commands are prefixes of one pipeline

| Command | Parse | Expand | Check | Emit | Run |
|---|---|---|---|---|---|
| `check`, `types` | yes | yes | yes | | |
| `build` | yes | yes | yes | yes | |
| `run` | yes | yes | yes | yes | yes |

"Expand" runs macros, so even `check` executes code from the program. Do not check source that you would not run. A
macro that does not end holds up `check`, `build`, and `run` until you stop them; `lsp` gives one up after ten seconds,
and at once when the text changes.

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
location. The number is the rule: `I0407` is [Section 4.7](../../SPEC.md) of the specification.

The compiler reports all mistakes of a program at once, but not their consequences: code that uses a definition with an
error is not blamed for it. As Go, it shows ten errors, and how many more there are. A name that is never used is
reported when nothing else is wrong.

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
