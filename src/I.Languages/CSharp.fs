// SPDX-License-Identifier: GPL-3.0-or-later

/// A C# region holds the members of a static class. Leading 'using' directives are outside the class.
namespace I.Languages

open System
open System.IO
open System.Text
open Microsoft.CodeAnalysis
open Microsoft.CodeAnalysis.CSharp
open I.Compiler

module private CSharpSource =
    let rec typeName (t: Type) : string =
        if t = typeof<Void> then "void"
        elif t.IsArray then typeName (nonNull (t.GetElementType())) + "[]"
        elif t.IsGenericType then
            let name = (nonNull t.FullName).Split('`')[0]
            let arguments = String.Join(", ", t.GetGenericArguments() |> Array.map typeName)
            $"global::{name}<{arguments}>"
        else "global::" + (nonNull t.FullName).Replace('+', '.')

    let generate (region: Region) (imports: ImportedFunction list) (className: string) : string =
        let source = StringBuilder()
        let line (text: string) = source.Append(text).Append('\n') |> ignore
        let lines = region.Text.Split '\n'
        let isHeader (l: string) =
            let l = l.Trim()
            l = "" || l.StartsWith("//", StringComparison.Ordinal)
            || (l.StartsWith("using ", StringComparison.Ordinal) && l.EndsWith(';') && not (l.Contains '('))
        let header = lines |> Array.takeWhile isHeader
        let at (number: int) = line $"#line {number} \"{region.Path}\""
        at region.Line
        for l in header do line l
        line "#line default"
        line $"public static class {className}"
        line "{"
        let parameters (i: ImportedFunction) = [ for n, t in List.indexed i.Parameters -> typeName t, $"a{n}" ]
        let delegateType (i: ImportedFunction) =
            let types = List.map typeName i.Parameters
            if i.Result <> typeof<Void> then
                $"""global::System.Func<{String.Join(", ", types @ [ typeName i.Result ])}>"""
            elif types.IsEmpty then "global::System.Action"
            else $"""global::System.Action<{String.Join(", ", types)}>"""
        for n, i in List.indexed imports do
            let declared = String.Join(", ", [ for t, a in parameters i -> $"{t} {a}" ])
            let passed = String.Join(", ", [ for _, a in parameters i -> a ])
            line $"    private static {delegateType i} iImport{n};"
            line $"    public static {typeName i.Result} @{i.Name}({declared}) => iImport{n}({passed});"
        if not imports.IsEmpty then
            let declared = String.Join(", ", [ for n, i in List.indexed imports -> $"{delegateType i} a{n}" ])
            let assignments = String.Join(" ", [ for n in 0 .. imports.Length - 1 -> $"iImport{n} = a{n};" ])
            line $"    public static void iBind({declared}) {{ {assignments} }}"
        at (region.Line + header.Length)
        for l in Array.skip header.Length lines do line l
        line "#line default"
        line "}"
        source.ToString()

type CSharp() =
    interface ILanguage with
        member _.Name = "C#"

        member _.Compile(region, imports, references) =
            let signature = [ for i in imports -> $"{i.Name}:{i.Parameters}:{i.Result}" ]
            let id = Host.identifier ([ region.Path; string region.Line; region.Text ] @ signature @ references)
            let className = "Region" + id
            let text = CSharpSource.generate region imports className
            let metadata =
                [ for path in Host.references references -> MetadataReference.CreateFromFile path :> MetadataReference ]
            let compilation =
                CSharpCompilation.Create(
                    "i.csharp." + id,
                    [ CSharpSyntaxTree.ParseText text ],
                    metadata,
                    CSharpCompilationOptions(OutputKind.DynamicallyLinkedLibrary, optimizationLevel = OptimizationLevel.Release))
            use stream = new MemoryStream()
            let result = compilation.Emit stream
            if not result.Success then
                let error = result.Diagnostics |> Seq.find (fun d -> d.Severity = DiagnosticSeverity.Error)
                let location = error.Location.GetMappedLineSpan()
                let at = location.StartLinePosition
                let line, column = if location.Path = region.Path then at.Line + 1, at.Character + 1 else region.Line, 1
                raise (RegionError($"{error.Id}: {error.GetMessage Globalization.CultureInfo.InvariantCulture}", line, column))
            Host.compiled (stream.ToArray()) className imports
