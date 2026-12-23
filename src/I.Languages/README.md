# I.Languages: C# and F# in foreign regions

A region is the text between two divider lines (Section 6.5 of the [specification](../../SPEC.md)). The compiler
splits files and checks types; a language only turns a region into .NET methods, through `ILanguage` in
[`Language.fs`](../I.Compiler/Language.fs):

- it receives the text, the functions that the region can call with their .NET signatures, and the references;
- it returns the public static methods that the region exports, and a method that receives the i functions.

The i functions arrive as delegates, so the generated assembly does not reference the assembly of the program.

| File | Language |
|---|---|
| [`CSharp.fs`](CSharp.fs) | C#, compiled by Roslyn |
| [`FSharp.fs`](FSharp.fs) | F#, compiled by FSharp.Compiler.Service |

HTML needs no compiler and is part of `I.Compiler`. A plug-in is an assembly with public types that implement
`ILanguage`; load it with `--language`.
