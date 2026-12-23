# C#, F#, and HTML

.NET is reached through foreign regions, which start at a line such as `--- C#`. The public functions of a region are
names of its module, and a region calls i functions as members of `I`. Names are respelled when they cross, so each
language keeps its conventions.

| Module | Contents |
|---|---|
| [`dotnet`](src/dotnet.i) | functions, types, and interfaces of .NET, wrapped in C# |
| [`callbacks`](src/callbacks.i) | regions in C# and F# that call i functions, and an HTML page |
| [`main`](src/main.i) | the entry point |

```console
$ i run examples/interop
```
