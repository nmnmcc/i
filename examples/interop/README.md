# C#, F#, and HTML

.NET is reached through foreign regions, which start at a line such as `--- csharp`. The public functions of a region are
names of its module, and a region calls i functions as members of `I`. Names are respelled when they cross, so each
language keeps its conventions.

The compiler cannot see what a function in another language does, so a function of a region needs `#Foreign`, which only
`main` receives. The word `pure`, as in `--- csharp pure`, is the promise of the author that the type of each function says all
that it does; such a function needs nothing.

A value of i does not change. .NET shares an array of i as an `ImmutableArray<T>`, and gets a copy that it can change as a
`T[]`. A nominal type is a struct, so `point with { X = 1 }` in C# is another point. A union with a name is a union of C# 15,
so a region switches over a `Shape` and returns an `Option`, and a set without labels is a tuple.

| Module | Contents |
|---|---|
| [`dotnet`](src/dotnet.i) | functions, types, and interfaces of .NET, wrapped in C# |
| [`callbacks`](src/callbacks.i) | regions in C# and F# that call i functions, and an HTML page |
| [`shapes`](src/shapes.i) | a union of i, an `Option`, and a tuple in C# and in F# |
| [`machines`](src/machines.i) | a service whose functions are not pure |
| [`main`](src/main.i) | the entry point |

```console
$ i run examples/interop
```
