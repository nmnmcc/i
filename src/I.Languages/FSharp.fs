// SPDX-License-Identifier: GPL-3.0-or-later

/// An F# region holds the declarations of a module.
namespace I.Languages

open System
open System.IO
open System.Text
open FSharp.Compiler.CodeAnalysis
open FSharp.Compiler.Diagnostics
open I.Compiler

module private FSharpSource =
    let rec typeName (t: Type) : string =
        if t = typeof<Void> then "unit"
        elif t.IsArray then "(" + typeName (nonNull (t.GetElementType())) + ")[]"
        elif t.IsGenericType then
            let name = (nonNull t.FullName).Split('`')[0]
            let arguments = String.Join(", ", t.GetGenericArguments() |> Array.map typeName)
            $"global.{name}<{arguments}>"
        else "global." + (nonNull t.FullName).Replace('+', '.')

    let generate (region: Region) (imports: ImportedFunction list) (moduleName: string) : string =
        let source = StringBuilder()
        let line (text: string) = source.Append(text).Append('\n') |> ignore
        line $"module {moduleName}"
        let delegateType (i: ImportedFunction) =
            let types = List.map typeName i.Parameters
            if i.Result <> typeof<Void> then
                $"""global.System.Func<{String.Join(", ", types @ [ typeName i.Result ])}>"""
            elif types.IsEmpty then "global.System.Action"
            else $"""global.System.Action<{String.Join(", ", types)}>"""
        for n, i in List.indexed imports do
            let declared =
                if i.Parameters.IsEmpty then "()"
                else String.Join(" ", [ for m, t in List.indexed i.Parameters -> $"(a{m}: {typeName t})" ])
            let passed = String.Join(", ", [ for m in 0 .. i.Parameters.Length - 1 -> $"a{m}" ])
            line $"let mutable private iImport{n} = Unchecked.defaultof<{delegateType i}>"
            line $"let ``{i.Name}`` {declared} = iImport{n}.Invoke({passed})"
        if not imports.IsEmpty then
            let declared = String.Join(", ", [ for n, i in List.indexed imports -> $"a{n}: {delegateType i}" ])
            line $"let iBind ({declared}) ="
            for n in 0 .. imports.Length - 1 do line $"    iImport{n} <- a{n}"
        line $"# {region.Line} \"{region.Path}\""
        line region.Text
        source.ToString()

type FSharp() =
    let checker = lazy FSharpChecker.Create()

    interface ILanguage with
        member _.Name = "F#"

        member _.Compile(region, imports, references) =
            let signature = [ for i in imports -> $"{i.Name}:{i.Parameters}:{i.Result}" ]
            let id = Host.identifier ([ region.Path; string region.Line; region.Text ] @ signature @ references)
            let moduleName = "Region" + id
            let directory = Directory.CreateTempSubdirectory "i-fsharp-"
            try
                let source = Path.Combine(directory.FullName, moduleName + ".fs")
                let output = Path.Combine(directory.FullName, "i.fsharp." + id + ".dll")
                File.WriteAllText(source, FSharpSource.generate region imports moduleName)
                let arguments =
                    [| yield "fsc.dll"
                       yield "--noframework"
                       yield "--target:library"
                       yield "--optimize+"
                       yield "--deterministic+"
                       yield "--nologo"
                       yield "-o:" + output
                       for path in Host.references references @ [ typeof<list<int>>.Assembly.Location ] -> "-r:" + path
                       yield source |]
                let diagnostics, _ = checker.Value.Compile arguments |> Async.RunSynchronously
                match diagnostics |> Array.tryFind (fun d -> d.Severity = FSharpDiagnosticSeverity.Error) with
                | Some error ->
                    let inRegion = Path.GetFileName error.Range.FileName = Path.GetFileName region.Path
                    let line, column = if inRegion then error.StartLine, error.StartColumn + 1 else region.Line, 1
                    raise (RegionError($"{error.ErrorNumberText}: {error.Message.ReplaceLineEndings(String.Empty)}", line, column))
                | None -> Host.compiled (File.ReadAllBytes output) moduleName imports
            finally directory.Delete(recursive = true)
