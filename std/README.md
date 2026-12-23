# std: the standard library

The library of i is an ordinary package. It is written in i, and where it needs .NET it has `--- C#` regions, which
are the same regions that any program can write. It has no access that a program lacks, so it is also the largest
example of how to write an i library.

The compiler carries these files as resources. A program needs no `i.toml` entry and, for most names, no import.

## Modules

| Module | Contents | Use without an import |
|---|---|---|
| [`core`](src/core.i) | `@if`, `not`, `show`, `compare`, `hash`, `to_float`, `to_int` | every name |
| [`options`](src/options.i) | values that may be absent | `Option`, `#Some`, `#None`, `options.map` |
| [`results`](src/results.i) | outcomes that succeed or fail | `Result`, `#Ok`, `#Error`, `results.collect` |
| [`failures`](src/failures.i) | `raise` and `catch` | both |
| [`arrays`](src/arrays.i) | arrays: transform, search, sort, group | `arrays.map` |
| [`lists`](src/lists.i) | linked lists | `List`, `#Cons`, `#Nil`, `lists.fold` |
| [`maps`](src/maps.i) | immutable ordered maps | `#Map`, `maps.insert` |
| [`sets`](src/sets.i) | immutable ordered sets | `#Set`, `sets.union` |
| [`strings`](src/strings.i) | text and number parsing | `strings.split` |
| [`math`](src/math.i) | numbers and bits | `math.sqrt` |
| [`random`](src/random.i) | seeded pseudo-random numbers | `#Random`, `random.int` |
| [`states`](src/states.i) | mutable state as a service | `#State`, `states.run` |
| [`coroutines`](src/coroutines.i) | pausing functions, generators | `start`, `Step`, `#Done`, `#Wait` |
| [`io`](src/io.i) | console, files, arguments, environment | `print`, `io.read_line` |
| [`testing`](src/testing.i) | assertions | `testing.equal` |

[`prelude.i`](src/prelude.i) is the list of what every module imports without writing it. A module that defines or
imports a name hides the one of the library (Section 3.14 of the [specification](../SPEC.md)).

## Conventions

- **The subject comes first and the function last**, so that `|>` reads in order:
  `xs |> arrays.filter((x) { x > 0 }) |> arrays.map((x) { x * x })`.
- **The same word means the same thing** in every module: `map`, `filter`, `fold`, `find`, `contains`, `of_array`,
  `to_array`, `is_empty`.
- **A module is the plural of its type**, so it does not take the name that a variable wants: `maps`, not `map`.
- **Absence is an `Option`**, a failure that a program can handle is a `#Fail` service, and a mistake of the program
  stops it. `arrays.get` returns an `Option`; `arrays.at` stops the program.
- **A function that only matches its argument is its branches**, without a parameter and a match around them:
  `not = (#True()) { #False() } & (#False()) { #True() }`.
- **Every public function has a comment** that says what it does.

## Writing a module

A module reaches .NET through a region at its top, before the i definitions that use it:

```
(length, is_empty)

--- C#
public static long Length<T>(T[] items) => items.Length;

--- i
is_empty = <A>(items : Array(A)) -> Bool { length(items) == 0 }
```

A region is compiled once and then cached (see [`I.Languages`](../src/I.Languages/README.md)). A region that does not
call i functions, as here, costs nothing to type-check.

A region cannot build an i value such as `#Some(x)`. Pass it a function for each case instead, and let i build the
value:

```
index_of = (text : String, part : String) -> Option(Int) {
	search(text, part, (index : Int) -> Option(Int) { #Some(index) }, () -> Option(Int) { #None() })
}
```
