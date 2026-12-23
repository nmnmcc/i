# I.Languages: C# and F# in foreign regions

A region is the text between two divider lines (Section 6.4 of the [specification](../../SPEC.md)). The compiler
splits files and checks types; a language only turns a region into .NET methods, through `ILanguage` in
[`Language.fs`](../I.Compiler/Language.fs):

- it receives the text, the functions that the region can call with their .NET signatures, and the references;
- it returns the public static methods that the region exports, and a method that receives the i functions.

The i functions arrive as delegates, so the generated assembly does not reference the assembly of the program. A
generic i function arrives as a delegate over `Object`, and the language writes a generic method around it that
converts the result. A need is a parameter marked `I.Runtime.NeedAttribute`. The classes of nominal types are declared
once for all regions by [`Records.fs`](../I.Compiler/Records.fs).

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
