# I.Languages: C# and F# in foreign regions

A region is the text between two divider lines (Section 6.4 of the [specification](../../SPEC.md)). The compiler
splits files and checks types; a language only turns a region into .NET methods, through `ILanguage` in
[`Language.fs`](../I.Compiler/Language.fs):

- it receives the text, the functions that the region can call with their .NET signatures, and the references;
- it returns the public static methods that the region exports, and a method that receives the i functions;
- it says how it spells a name of i, and which unions of its own stand for unions of i, such as `option` of F# for `Option`;
- it says which .NET shared frameworks the region uses. For C# and F#, that is the argument of the region, such as
  `--- C# Microsoft.AspNetCore.App`. A region without it is compiled without the assemblies of that framework, and a
  program that uses it gets a `runtimeconfig.json`, or a framework reference, that asks for the framework.

What a function does beyond its type, no language can tell. So the checker gives each function of a region the need
`#Foreign`, unless the divider has the word `pure` in front of the argument, which is a promise of the author. A language
does not notice the word.

A region can export generic methods. The compiler instantiates them with `Object`, which is what every i value is, so
a generic method receives i values, and the arrays of them that an `ImmutableArray` stands for, as they are.

A region is compiled once. [`Host.fs`](Host.fs) keeps the assembly under a name that is the hash of everything that
decides it: the text, the place, the functions that it calls, the references, and the builds of the compiler. The
cache is in the local application data directory, or where `I_CACHE` says; deleting it is always safe.

The i functions arrive as delegates, so the generated assembly does not reference the assembly of the program. A
generic i function arrives as a delegate over `Object`, and the language writes a generic method around it that
converts the result. A need is a parameter marked `I.Runtime.NeedAttribute`. The structs of nominal types and of unions are
declared once for all regions by [`Structs.fs`](../I.Compiler/Structs.fs). They are in the global namespace, and the names that
a region opens hide them: `List<T>` is that of .NET after `using System.Collections.Generic`, and `global::List<T>` that of i.

| File | Language |
|---|---|
| [`CSharp.fs`](CSharp.fs) | C#, compiled by Roslyn |
| [`FSharp.fs`](FSharp.fs) | F#, compiled by FSharp.Compiler.Service |

A region calls them as members of a class or module `I`, so that an i function named `math` does not hide
`System.Math`.

Names are respelled at the boundary by `Names` in [`Language.fs`](../I.Compiler/Language.fs): the compiler turns a
.NET name into an i name, and a language chooses how it spells an i name.

HTML needs no compiler and is part of `I.Compiler`. A plug-in is an assembly with public types that implement
`ILanguage`; load it with `--language`.
