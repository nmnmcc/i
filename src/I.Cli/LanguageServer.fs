// SPDX-License-Identifier: GPL-3.0-or-later

/// A server for the Language Server Protocol on standard input and output. In i code it answers from the compiler;
/// in a foreign region it asks the language of the region.
module I.Cli.LanguageServer

open System
open System.Collections.Generic
open System.IO
open Newtonsoft.Json.Linq
open StreamJsonRpc
open I.Compiler

/// An object that is serialized as JSON.
let private json (value: 'a) : obj = nonNull (box value)

let private pathOf (uri: string) = Uri(uri).LocalPath
let private uriOf (path: string) = Uri(Path.GetFullPath path).AbsoluteUri

let rec private projectOf (directory: string | null) : string option =
    match directory with
    | null -> None
    | d when File.Exists(Path.Combine(d, Project.FileName)) -> Some d
    | d -> projectOf (Path.GetDirectoryName d)

let private isWord (c: char) = Char.IsAsciiLetterOrDigit c || c = '_'

/// The name at a column, and the module alias before it, if any.
let private wordAt (line: string) (column: int) : (string option * string) =
    let column = min column line.Length
    let mutable first = column
    while first > 0 && (isWord line[first - 1] || line[first - 1] = '#') do first <- first - 1
    let mutable last = column
    while last < line.Length && (isWord line[last] || line[last] = '#') do last <- last + 1
    let word = line.Substring(first, last - first)
    let qualifier =
        if first > 1 && line[first - 1] = '.' && isWord line[first - 2] then
            let mutable start = first - 1
            while start > 0 && isWord line[start - 1] do start <- start - 1
            Some(line.Substring(start, first - 1 - start))
        else None
    qualifier, word

/// The methods of the protocol. StreamJsonRpc requires a public type.
type Server(rpc: JsonRpc) =
    let documents = Dictionary<string, string>()
    /// The types of the top-level names at the last successful check of each file.
    let known = Dictionary<string, (string * string) list>()
    let published = HashSet<string>()

    let sources (path: string) : Project.Source list =
        let current (source: Project.Source) =
            match documents.TryGetValue(Path.GetFullPath source.Path) with
            | true, text -> { source with Text = text }
            | _ -> source
        match projectOf (Path.GetDirectoryName path) with
        | Some directory ->
            let project = Project.load true directory
            List.iter Interop.addReference project.References
            let all = List.map current project.Sources
            if all |> List.exists (fun s -> Path.GetFullPath s.Path = path) then all
            else [ current (Project.script path "") ]
        | None -> [ current (Project.script path "") ]

    let publish (path: string) (diagnostics: obj list) =
        rpc.NotifyWithParameterObjectAsync(
            "textDocument/publishDiagnostics",
            {| uri = uriOf path; diagnostics = Array.ofList diagnostics |})
        |> ignore

    let analyze (path: string) =
        for other in published do publish other []
        published.Clear()
        // Severity 1 is an error. Tag 1 marks what is not needed, which an editor fades.
        let diagnostic (rule: string) (message: string) (line: int) (column: int) (tags: int list) =
            let start = {| line = max 0 (line - 1); character = max 0 (column - 1) |}
            let code =
                match rule.Split '.' with
                | [| chapter; number |] -> $"I{int chapter:D2}{int number:D2}"
                | _ -> "I0000"
            json
                {| range = {| start = start; ``end`` = {| line = start.line; character = start.character + 1 |} |}
                   severity = 1
                   code = code
                   source = "i"
                   tags = List.toArray tags
                   message = Modules.display message |}
        let report (file: string) (diagnostics: obj list) =
            published.Add file |> ignore
            publish file diagnostics
        try
            Compiler.onLargeStack (fun () ->
                let all = sources path
                try
                    let types, unused = Compiler.types all
                    known[path] <- types
                    publish path []
                    // Every name that is never used, not only the first.
                    for file, faults in unused |> List.groupBy (fun (_, _, position) -> position.File) do
                        if file >= 0 && file < all.Length then
                            report all[file].Path [ for rule, message, p in faults -> diagnostic rule message p.Line p.Column [ 1 ] ]
                with CompileError(rule, message, position) ->
                    match position with
                    | Some p when p.File >= 0 && p.File < all.Length ->
                        report all[p.File].Path [ diagnostic rule message p.Line p.Column [] ]
                    | _ -> report path [ diagnostic rule message 1 1 [] ])
        with e ->
            report path [ diagnostic "0" e.Message 1 1 [] ]

    let text (path: string) =
        match documents.TryGetValue path with
        | true, t -> t
        | _ -> File.ReadAllText path

    /// The region that contains a line, if any.
    let regionAt (path: string) (line: int) =
        let _, regions = Regions.split path (text path)
        regions |> List.tryFind (fun r -> line >= r.Line && line < r.Line + r.Text.Split('\n').Length)

    let serviceOf (region: Region) =
        match Languages.Find region.Language with
        | Some(:? ILanguageService as service) -> Some service
        | _ -> None

    /// The line and column of a top-level definition, in this file or else in another file of the project.
    let definition (path: string) (name: string) : (string * int * int) option =
        let all = sources path
        let current, others = all |> List.partition (fun s -> Path.GetFullPath s.Path = path)
        current @ others
        |> List.tryPick (fun source ->
            try
                let body, _ = Regions.split source.Path source.Text
                let statements = (Parser.parseModule 0 body).Statements
                statements
                |> List.tryPick (function
                    | Let(p, pattern, _) when List.contains name (Ast.patNames pattern) -> Some(source.Path, p.Line, p.Column)
                    | TypeDef(p, n, _, _) when n = name -> Some(source.Path, p.Line, p.Column)
                    | _ -> None)
            with CompileError _ -> None)

    let shortName (qualified: string) =
        match qualified.LastIndexOf '.' with
        | -1 -> qualified
        | i -> qualified.Substring(i + 1)

    let position (p: JToken) =
        let at = nonNull p["position"]
        pathOf ((nonNull p["textDocument"]).Value<string>("uri") |> nonNull),
        int (string (nonNull at["line"])) + 1,
        int (string (nonNull at["character"])) + 1

    let lineOf (path: string) (line: int) =
        let lines = (text path).Split '\n'
        if line <= lines.Length then lines[line - 1].TrimEnd '\r' else ""

    let location (path: string) (line: int) (column: int) =
        let start = {| line = line - 1; character = column - 1 |}
        json {| uri = uriOf path; range = {| start = start; ``end`` = start |} |}

    [<JsonRpcMethod("initialize", UseSingleObjectParameterDeserialization = true)>]
    member _.Initialize(_: JToken) : obj =
        json
            {| capabilities =
                {| textDocumentSync = 1
                   completionProvider = {| triggerCharacters = [| "." |] |}
                   hoverProvider = true
                   definitionProvider = true
                   documentFormattingProvider = true |} |}

    [<JsonRpcMethod("initialized", UseSingleObjectParameterDeserialization = true)>]
    member _.Initialized(_: JToken) = ()

    [<JsonRpcMethod("textDocument/didOpen", UseSingleObjectParameterDeserialization = true)>]
    member _.DidOpen(p: JToken) =
        let document = nonNull p["textDocument"]
        let path = pathOf (nonNull (document.Value<string>("uri")))
        documents[path] <- nonNull (document.Value<string>("text"))
        analyze path

    [<JsonRpcMethod("textDocument/didChange", UseSingleObjectParameterDeserialization = true)>]
    member _.DidChange(p: JToken) =
        let path = pathOf (nonNull ((nonNull p["textDocument"]).Value<string>("uri")))
        let change = nonNull (nonNull p["contentChanges"]).Last
        documents[path] <- nonNull (change.Value<string>("text"))
        analyze path

    [<JsonRpcMethod("textDocument/didClose", UseSingleObjectParameterDeserialization = true)>]
    member _.DidClose(p: JToken) =
        documents.Remove(pathOf (nonNull ((nonNull p["textDocument"]).Value<string>("uri")))) |> ignore

    /// Replaces the document with its one layout. A document that does not parse is left as it is.
    [<JsonRpcMethod("textDocument/formatting", UseSingleObjectParameterDeserialization = true)>]
    member _.Formatting(p: JToken) : obj =
        let path = pathOf (nonNull ((nonNull p["textDocument"]).Value<string>("uri")))
        let source = text path
        try
            let result = Compiler.onLargeStack (fun () -> Formatter.format 0 path source)
            if result = source then json [||]
            else
                let lines = source.Split '\n'
                let stop = {| line = lines.Length - 1; character = lines[lines.Length - 1].Length |}
                json [| {| range = {| start = {| line = 0; character = 0 |}; ``end`` = stop |}; newText = result |} |]
        with CompileError _ -> json [||]

    [<JsonRpcMethod("textDocument/completion", UseSingleObjectParameterDeserialization = true)>]
    member _.Completion(p: JToken) : obj =
        let path, line, column = position p
        // The numbers of CompletionItemKind.
        let kind name =
            match name with
            | "function" -> 3
            | "type" -> 7
            | "keyword" -> 14
            | "value" -> 6
            | _ -> 2
        let items =
            match regionAt path line with
            | Some region ->
                match serviceOf region with
                | Some service ->
                    Compiler.onLargeStack (fun () ->
                        service.Complete(region, Languages.ImportsOf region, Interop.referencePaths (), line, column))
                | None -> []
            | None ->
                let qualifier, _ = wordAt (lineOf path line) (column - 1)
                let names = match known.TryGetValue path with | true, n -> n | _ -> []
                [ for name, type' in names do
                      let label = shortName name
                      let kind = if type'.Contains "->" then "function" else "value"
                      match qualifier with
                      | Some alias ->
                          if name.Contains($"/{alias}.", StringComparison.Ordinal) then yield { Label = label; Kind = kind }
                      | None -> yield { Label = label; Kind = kind } ]
                |> List.distinct
        json [| for item in items -> {| label = item.Label; kind = kind item.Kind |} |]

    [<JsonRpcMethod("textDocument/hover", UseSingleObjectParameterDeserialization = true)>]
    member _.Hover(p: JToken) : objnull =
        let path, line, column = position p
        let shown =
            match regionAt path line with
            | Some region ->
                serviceOf region
                |> Option.bind (fun service ->
                    Compiler.onLargeStack (fun () ->
                        service.Hover(region, Languages.ImportsOf region, Interop.referencePaths (), line, column)))
                |> Option.map (fun t -> region.Language, t)
            | None ->
                let _, word = wordAt (lineOf path line) (column - 1)
                match known.TryGetValue path with
                | true, names ->
                    names
                    |> List.tryFind (fun (name, _) -> shortName name = word)
                    |> Option.map (fun (name, type') -> "i", $"{shortName name} : {type'}")
                | _ -> None
        match shown with
        | Some(language, content) ->
            let tag =
                match language with
                | "C#" -> "csharp"
                | "F#" -> "fsharp"
                | other -> other
            json {| contents = {| kind = "markdown"; value = $"```{tag}\n{content}\n```" |} |}
        | None -> null

    [<JsonRpcMethod("textDocument/definition", UseSingleObjectParameterDeserialization = true)>]
    member _.Definition(p: JToken) : objnull =
        let path, line, column = position p
        let _, word = wordAt (lineOf path line) (column - 1)
        let named (name: string) =
            definition path name |> Option.map (fun (file, l, c) -> location file l c)
        let found =
            match regionAt path line with
            | Some region ->
                serviceOf region
                |> Option.bind (fun service ->
                    Compiler.onLargeStack (fun () ->
                        service.Definition(region, Languages.ImportsOf region, Interop.referencePaths (), line, column)))
                |> Option.bind (function
                    | InRegion(l, c) -> Some(location path l c)
                    | Imported name -> named name)
            | None -> named word
        match found with
        | Some value -> value
        | None -> null

    [<JsonRpcMethod("shutdown")>]
    member _.Shutdown() : objnull = null

    [<JsonRpcMethod("exit")>]
    member _.Exit() = exit 0

/// Serves one editor until it closes the connection.
let serve () : int =
    let input = Console.OpenStandardInput()
    let output = Console.OpenStandardOutput()
    // Code that runs while the program compiles must not write into the protocol.
    Console.SetOut Console.Error
    use formatter = new JsonMessageFormatter()
    use handler = new HeaderDelimitedMessageHandler(output, input, formatter)
    use rpc = new JsonRpc(handler)
    rpc.AddLocalRpcTarget(Server rpc)
    rpc.StartListening()
    rpc.Completion.Wait()
    0
