// SPDX-License-Identifier: GPL-3.0-or-later

/// An F# region holds the declarations of a module.
namespace I.Languages

open System
open System.IO
open System.Text
open FSharp.Compiler.CodeAnalysis
open FSharp.Compiler.Diagnostics
open FSharp.Compiler.EditorServices
open FSharp.Compiler.Symbols
open FSharp.Compiler.Syntax
open FSharp.Compiler.Text
open FSharp.Compiler.Tokenization
open I.Compiler

module private FSharpSource =
    /// The types that a region declares, which names can refer to instead of one of i.
    let declarations = RegularExpressions.Regex(@"(?m)^\s*(?:type|and)\s+(?:(?:private|internal|public)\s+)?(\w+)")

    /// The namespaces and modules that a region opens.
    let opens = RegularExpressions.Regex(@"(?m)^\s*open\s+([\w.]+)")

    let private applied (generic': Type) (arguments: string seq) : string =
        let name = (nonNull generic'.FullName).Split('`')[0]
        // F# writes 'Option' for the type that is 'FSharpOption' to others.
        let isOwn = generic'.Assembly = typeof<list<int>>.Assembly
        let name = if isOwn then name.Replace(".FSharp.Core.FSharp", ".FSharp.Core.") else name
        $"""global.{name}<{String.Join(", ", arguments)}>"""

    let rec typeName (t: Type) : string =
        if t = typeof<Void> then "unit"
        elif t.IsArray then "(" + typeName (nonNull (t.GetElementType())) + ")[]"
        elif t.IsGenericType then applied t (Seq.map typeName (t.GetGenericArguments()))
        else "global." + (nonNull t.FullName).Replace('+', '.')

    let rec written (t: ForeignType) : string =
        match t with
        | Value t -> typeName t
        | Generic name -> "'" + name
        | Applied(generic', arguments) -> applied generic' (List.map written arguments)

    let private listed (generics: string list) =
        if generics.IsEmpty then "" else $"""<{String.Join(", ", [ for g in generics -> "'" + g ])}>"""

    let conversions () =
        Generics.Conversions
            { Type = written
              Box = fun value -> $"box ({value})"
              Unbox = fun t value -> $"unbox<{written t}> (global.I.Runtime.Conversions.ToClr({value}, typeof<{written t}>))"
              Elements =
                fun count body ->
                    let names = [ for i in 1 .. count -> $"e{i}" ]
                    if count = 1 then body [ "x.Item1" ] else $"""(let struct ({String.Join(", ", names)}) = x in {body names})"""
              // Without 'new', 'Some' and 'None' of i would be those of F#.
              New = fun t arguments -> $"""(new {written t}({String.Join(", ", arguments)}))"""
              Function =
                fun t count body ->
                    let names = [ for i in 0 .. count - 1 -> $"p{i}" ]
                    let parameters = if names.IsEmpty then "()" else String.Join(" ", names)
                    $"{written t}(fun {parameters} -> {body names})"
              Cases =
                fun target value cases ->
                    let cases = [ for t, result in cases -> $"""| :? ({written t}) as c -> {result "c"} """ ]
                    $"""(match {value} with {String.Concat cases}| _ -> Unchecked.defaultof<{written target}>)"""
              Named =
                fun value cases ->
                    let case name (fields: string list) = if fields.IsEmpty then name else $"""{name}({String.Join(", ", fields)})"""
                    let cases =
                        [ for name, count, changed in cases ->
                              let fields = [ for i in 1 .. count -> $"c{i}" ]
                              $"| {case name fields} -> {case name (changed fields)} " ]
                    $"(match {value} with {String.Concat cases})"
              Call = fun name generics value -> $"{name}{listed generics} ({value})"
              Define = fun name generics from upTo body -> $"{name}{listed generics} (x: {written from}) : {written upTo} = {body}" }

    /// Returns the source and the number of lines before the region. Editors ask for the source without a line
    /// directive.
    let generate (directive: bool) (region: Region) (imports: ImportedFunction list) (moduleName: string) : string * int =
        let source = StringBuilder()
        let line (text: string) = source.Append(text).Append('\n') |> ignore
        line $"module {moduleName}"
        // The types of i have no namespace, so they would hide 'Some' and other names of F#.
        line "open FSharp.Core"
        line "open FSharp.Collections"
        line "type Need = global.I.Runtime.NeedAttribute"
        let delegateType (i: ImportedFunction) =
            let types = [ for t in i.Parameters -> typeName (ForeignTypes.erased t) ]
            if i.Result <> Value typeof<Void> then
                $"""global.System.Func<{String.Join(", ", types @ [ typeName (ForeignTypes.erased i.Result) ])}>"""
            elif types.IsEmpty then "global.System.Action"
            else $"""global.System.Action<{String.Join(", ", types)}>"""
        // The i functions are members of 'I', so their names cannot hide the names of .NET.
        if not imports.IsEmpty then
            let conversions = conversions ()
            let functions = Collections.Generic.List<string>()
            line "module I ="
            for n, i in List.indexed imports do
                let declared =
                    if i.Parameters.IsEmpty then "()"
                    else String.Join(" ", [ for m, t in List.indexed i.Parameters -> $"(a{m}: {written t})" ])
                let passed = String.Join(", ", [ for m, t in List.indexed i.Parameters -> conversions.Convert true t $"a{m}" ])
                let result = conversions.Convert false i.Result $"iImport{n}.Invoke({passed})"
                line $"    let mutable internal iImport{n} = Unchecked.defaultof<{delegateType i}>"
                functions.Add $"    let ``{Names.camel i.Name}``{listed i.Generics} {declared} = {result}"
            conversions.Functions
            |> List.iteri (fun n conversion -> line $"""    {(if n = 0 then "let rec" else "and")} internal {conversion}""")
            for f in functions do line f
            let declared = String.Join(", ", [ for n, i in List.indexed imports -> $"a{n}: {delegateType i}" ])
            line $"let iBind ({declared}) ="
            for n in 0 .. imports.Length - 1 do line $"    I.iImport{n} <- a{n}"
        if directive then line $"# {region.Line} \"{region.Path}\""
        let before = source.ToString().Split('\n').Length - 1
        line region.Text
        source.ToString(), before

type FSharp() =
    let checker = lazy FSharpChecker.Create()

    interface ILanguage with
        member _.Name = "F#"

        member _.Frameworks region = Host.frameworks region

        member _.Spelling name = Names.camel name

        member _.Unions = [ typedefof<option<_>>; typedefof<Result<_, _>> ]

        member this.Compile(region, imports, references) =
            let id = Host.identifier region imports references
            let moduleName = "Region" + id
            let image = Host.image ("i.fsharp." + id) (fun () -> this.Emit(region, imports, references, id, moduleName))
            Host.compiled region image moduleName (not imports.IsEmpty)

    member private _.Emit
        (region: Region, imports: ImportedFunction list, references: string list, id: string, moduleName: string)
        : byte[] =
        let directory = Directory.CreateTempSubdirectory "i-fsharp-"
        try
            let source = Path.Combine(directory.FullName, moduleName + ".fs")
            let output = Path.Combine(directory.FullName, "i.fsharp." + id + ".dll")
            File.WriteAllText(source, fst (FSharpSource.generate true region imports moduleName))
            let arguments =
                [| yield "fsc.dll"
                   yield "--noframework"
                   yield "--target:library"
                   yield "--optimize+"
                   // A 'match' that leaves a value out would only fail when it gets that value.
                   yield "--warnaserror+:25"
                   yield "--deterministic+"
                   yield "--nologo"
                   yield "-o:" + output
                   for path in Host.references references (Host.frameworks region) -> "-r:" + path
                   yield source |]
            let diagnostics, _ = checker.Value.Compile arguments |> Async.RunSynchronously
            let errors =
                [ for error in diagnostics do
                      if error.Severity = FSharpDiagnosticSeverity.Error then
                          let inside = Path.GetFileName error.Range.FileName = Path.GetFileName region.Path
                          { Rule = "6.4"
                            Message = $"{error.ErrorNumberText}: {error.Message.ReplaceLineEndings(String.Empty)}"
                            Line = (if inside then error.StartLine else region.Line)
                            Column = (if inside then error.StartColumn + 1 else 1) } ]
            if errors.IsEmpty then File.ReadAllBytes output else raise (RegionError errors)
        finally directory.Delete(recursive = true)

    /// Checks the source of a region, and passes the results with the line of the cursor in that source.
    member private _.Edit
        (
            region: Region,
            imports,
            references,
            line: int,
            ask: FSharpParseFileResults -> FSharpCheckFileResults -> int -> string -> 'a
        ) : 'a option =
        let text, before = FSharpSource.generate false region imports "Region"
        let lines = text.Split '\n'
        let generated = before + line - region.Line
        if line < region.Line || generated >= lines.Length then None
        else
            let file = Path.Combine(Path.GetTempPath(), "i-region.fs")
            let arguments =
                [| yield "--noframework"
                   yield "--target:library"
                   for path in Host.references references (Host.frameworks region) -> "-r:" + path
                   yield file |]
            let options =
                { checker.Value.GetProjectOptionsFromCommandLineArgs("region.fsproj", arguments) with
                    SourceFiles = [| file |] }
            let parsed, answer =
                checker.Value.ParseAndCheckFileInProject(file, hash text, SourceText.ofString text, options)
                |> Async.RunSynchronously
            match answer with
            | FSharpCheckFileAnswer.Succeeded checked' -> Some(ask parsed checked' (generated + 1) lines[generated])
            | FSharpCheckFileAnswer.Aborted -> None

    interface ILanguageService with
        member _.Types(region, isType) =
            let opened = [ for found in FSharpSource.opens.Matches region.Text -> found.Groups[1].Value ]
            let declared = set [ for found in FSharpSource.declarations.Matches region.Text -> found.Groups[1].Value ]
            let isOwn name = isType name && not (declared.Contains name) && not (Interop.isOpened opened [ 0 .. 4 ] name)
            let tokenizer = FSharpSourceTokenizer([], Some "region.fs", None)
            let mutable state = FSharpTokenizerLexState.Initial
            [ for index, line in Array.indexed (region.Text.Split '\n') do
                  let tokens = tokenizer.CreateLineTokenizer line
                  let mutable previous = ""
                  let mutable isDone = false
                  while not isDone do
                      match tokens.ScanToken state with
                      | Some token, next ->
                          state <- next
                          let name = line.Substring(token.LeftColumn, token.FullMatchedLength)
                          if token.TokenName = "IDENT" && previous <> "DOT" && isOwn name then
                              yield name, region.Line + index, token.LeftColumn + 1
                          previous <- token.TokenName
                      | None, next ->
                          state <- next
                          isDone <- true ]

        member _.Definitions(region) =
            let text, before = FSharpSource.generate false region [] "Region"
            let file = "region.fs"
            let options = { FSharpParsingOptions.Default with SourceFiles = [| file |] }
            let parsed = checker.Value.ParseFile(file, SourceText.ofString text, options) |> Async.RunSynchronously
            let rec named (pattern: SynPat) =
                match pattern with
                | SynPat.LongIdent(longDotId = SynLongIdent(id = [ name ]); accessibility = None)
                | SynPat.Named(ident = SynIdent(name, _); accessibility = None) -> [ name ]
                | SynPat.Typed(pat = inner)
                | SynPat.Paren(pat = inner) -> named inner
                | _ -> []
            [ match parsed.ParseTree with
              | ParsedInput.ImplFile(ParsedImplFileInput(contents = contents)) ->
                  for SynModuleOrNamespace(decls = declarations) in contents do
                      for declaration in declarations do
                          match declaration with
                          | SynModuleDecl.Let(bindings = bindings) ->
                              for SynBinding(headPat = pattern) in bindings do
                                  for name in named pattern do
                                      let at = name.idRange
                                      if at.StartLine > before then
                                          yield name.idText, region.Line + at.StartLine - before - 1, at.StartColumn + 1
                          | _ -> ()
              | _ -> () ]

        member this.Fields(region, imports, references) =
            Host.fields region imports references (fun () ->
                let _, before = FSharpSource.generate false region imports "Region"
                this.Edit(region, imports, references, region.Line, fun _ checked' _ _ ->
                    [ for found in checked'.GetAllUsesOfAllSymbolsInFile() do
                          match found.Symbol with
                          | :? FSharpField as field when field.Assembly.SimpleName.StartsWith("i.types.", StringComparison.Ordinal) ->
                              let at = found.Range
                              match field.DeclaringEntity with
                              | Some entity when at.StartLine > before ->
                                  // The range of a qualified name ends with the name.
                                  let column = at.EndColumn - field.DisplayNameCore.Length + 1
                                  yield field.DisplayNameCore, entity.DisplayNameCore, region.Line + at.EndLine - before - 1, column
                              | _ -> ()
                          | _ -> () ])
                |> Option.defaultValue [])

        member this.Complete(region, imports, references, line, column) =
            this.Edit(region, imports, references, line, fun parsed checked' line text ->
                let partial = QuickParse.GetPartialLongNameEx(text, min (column - 2) (text.Length - 1))
                [ for item in checked'.GetDeclarationListInfo(Some parsed, line, text, partial).Items ->
                    { Label = item.NameInList; Kind = "member" } ])
            |> Option.defaultValue []

        member this.Hover(region, imports, references, line, column) =
            this.Edit(region, imports, references, line, fun _ checked' line text ->
                match QuickParse.GetCompleteIdentifierIsland true text (column - 1) with
                | None -> None
                | Some(island, finish, _) ->
                    let names = List.ofArray (island.Split '.')
                    let (ToolTipText elements) = checked'.GetToolTip(line, finish, text, names, FSharpTokenTag.Identifier)
                    let shown =
                        [ for element in elements do
                              match element with
                              | ToolTipElement.Group items ->
                                  for item in items ->
                                      item.MainDescription.Text
                              | _ -> () ]
                    if shown.IsEmpty then None else Some(String.Join("\n", shown)))
            |> Option.flatten

        member this.Definition(region, imports, references, line, column) =
            let _, before = FSharpSource.generate false region imports "Region"
            this.Edit(region, imports, references, line, fun _ checked' line text ->
                match QuickParse.GetCompleteIdentifierIsland true text (column - 1) with
                | None -> None
                | Some(island, finish, _) ->
                    let names = List.ofArray (island.Split '.')
                    match checked'.GetDeclarationLocation(line, finish, text, names) with
                    | FindDeclResult.DeclFound range when range.StartLine > before ->
                        Some(InRegion(region.Line + range.StartLine - before - 1, range.StartColumn + 1))
                    | FindDeclResult.DeclFound _ ->
                        let name = List.last names
                        imports
                        |> List.tryFind (fun i -> Names.camel i.Name = name)
                        |> Option.map (fun i -> Imported i.Name)
                    | _ -> None)
            |> Option.flatten

        member this.References(region, imports, references, line, column) =
            let _, before = FSharpSource.generate false region imports "Region"
            this.Edit(region, imports, references, line, fun _ checked' line text ->
                match QuickParse.GetCompleteIdentifierIsland true text (column - 1) with
                | None -> []
                | Some(island, finish, _) ->
                    match checked'.GetSymbolUseAtLocation(line, finish, text, List.ofArray (island.Split '.')) with
                    | None -> []
                    | Some symbol ->
                        [ for found in checked'.GetUsesOfSymbolInFile symbol.Symbol do
                              let at = found.Range
                              // The range of a qualified name ends with the name.
                              let start = at.EndColumn - symbol.Symbol.DisplayNameCore.Length + 1
                              if at.StartLine > before then yield region.Line + at.EndLine - before - 1, start ]
                        |> List.distinct)
            |> Option.defaultValue []
