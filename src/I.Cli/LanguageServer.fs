// SPDX-License-Identifier: GPL-3.0-or-later

/// A server for the Language Server Protocol on standard input and output. One thread owns all that the server knows and
/// answers one request after another. When it has none, it checks the programs whose files are open.
module I.Cli.LanguageServer

open System
open System.Collections.Concurrent
open System.Collections.Generic
open System.IO
open System.Reflection
open System.Text.RegularExpressions
open System.Threading
open System.Threading.Tasks
open Newtonsoft.Json
open Newtonsoft.Json.Linq
open StreamJsonRpc
open I.Compiler
open I.Cli.Workspace
open I.Cli.Editor
open I.Cli.Completion

/// The version of the toolchain, with the commit that it was built from.
let version =
    Reflection.Assembly.GetExecutingAssembly()
    |> Reflection.CustomAttributeExtensions.GetCustomAttribute<Reflection.AssemblyInformationalVersionAttribute>
    |> nonNull
    |> fun attribute -> attribute.InformationalVersion

/// How long the server waits for the next change before it checks the programs, in milliseconds.
[<Literal>]
let private Pause = 150

/// An object that is serialized as JSON.
let private json (value: 'a) : obj = nonNull (box value)

/// A part of an answer that can be missing.
let private optional (value: obj option) : objnull =
    match value with
    | Some value -> value
    | None -> null

let private isTrue (value: JToken | null) (otherwise: bool) =
    match value with
    | null -> otherwise
    | value -> string value = "True"

let private pathOf (uri: string) = Uri(uri).LocalPath
let private uriOf (path: string) = Uri(path).AbsoluteUri

/// The protocol counts lines and characters from 0.
let private position (at: Place) = {| line = at.Line - 1; character = at.Column - 1 |}
let private range (r: Range) = {| start = position r.From; ``end`` = position r.To |}
let private location (r: Range) = json {| uri = uriOf r.Path; range = range r |}

let private textEdit (edit: Edit) = {| range = range edit.Range; newText = edit.Text |}

let private workspaceEdit (edits: Edit list) =
    let changes = Dictionary<string, obj>()
    for path, edits in edits |> List.groupBy (fun e -> e.Range.Path) do
        changes[uriOf path] <- json [| for edit in edits -> textEdit edit |]
    {| changes = changes |}

/// The numbers of CompletionItemKind.
let private completionKind (kind: Kind) =
    match kind with
    | Function -> 3
    | Value
    | Parameter -> 6
    | Type -> 7
    | Module -> 9
    | Label -> 5
    | Keyword -> 14

/// The numbers of SymbolKind.
let private symbolKind (kind: Kind) =
    match kind with
    | Function -> 12
    | Type -> 23
    | Module -> 2
    | Label -> 8
    | Value
    | Parameter
    | Keyword -> 13

let private tokenTypes = [| "namespace"; "type"; "function"; "variable"; "parameter"; "property" |]

let private tokenType (kind: Kind) =
    match kind with
    | Module -> 0
    | Type -> 1
    | Function -> 2
    | Value
    | Keyword -> 3
    | Parameter -> 4
    | Label -> 5

let private markdown (language: string) (code: string) (text: string) =
    let code = if code = "" then "" else $"```{language}\n{code}\n```"
    let text = if code <> "" && text <> "" then "\n\n" + text else text
    {| kind = "markdown"; value = code + text |}

/// Where the specification explains the rule of an error. The headings name the sections.
let private explanations =
    lazy
        let assembly = Assembly.GetExecutingAssembly()
        use stream = nonNull (assembly.GetManifestResourceStream "SPEC.md")
        use reader = new StreamReader(stream)
        dict
            [ for heading in Regex.Matches(reader.ReadToEnd(), @"^#+ ((\d+\.\d+)\. .*?)\r?$", RegexOptions.Multiline) do
                  // GitHub makes the name of a heading this way.
                  let anchor = Regex.Replace(heading.Groups[1].Value.ToLowerInvariant(), @"[^\w\- ]", "").Replace(' ', '-')
                  yield heading.Groups[2].Value, $"https://github.com/nmnmcc/i/blob/main/SPEC.md#{anchor}" ]

/// The methods of the protocol. StreamJsonRpc requires a public type, and calls them in the order of the messages.
type Server(rpc: JsonRpc) =
    let workspace = Workspace()
    let queue = new BlockingCollection<unit -> unit>()
    /// The files with diagnostics, by the program that they were found in.
    let published = Dictionary<string, Set<string>>()
    let mutable changed = false
    /// The files that the editor reports when they change outside it, as patterns.
    let watched = HashSet<string>()
    /// What was offered last. The editor asks for more about the one that somebody looks at.
    let mutable offered : Suggestion[] = [||]
    /// Whether the editor can run the commands of this server's code lenses.
    let mutable runs = false
    /// Whether the editor has asked the server to shut down, which the exit status reports.
    let mutable closing = false

    let notify (name: string) (parameters: obj) = rpc.NotifyWithParameterObjectAsync(name, parameters) |> ignore

    /// Asks the editor to report changes of files. One that cannot has the next change or save instead.
    let watch (patterns: string seq) =
        let added = [| for pattern in patterns do if watched.Add pattern then pattern |]
        if added.Length > 0 then
            let watchers = [| for pattern in added -> {| globPattern = pattern |} |]
            let registration =
                {| id = $"files-{watched.Count}"; ``method`` = "workspace/didChangeWatchedFiles"; registerOptions = {| watchers = watchers |} |}
            task {
                try
                    let! _ = rpc.InvokeWithParameterObjectAsync<JToken>("client/registerCapability", {| registrations = [| registration |] |})
                    ()
                with e -> eprintfn "%s" e.Message
            }
            |> ignore

    /// The patterns of a path that a program has read: the file, and what is in the directory. The editor knows the files by
    /// their names, and what has another meaning in a pattern stands for any character.
    let patternsOf (read: Reads.Read) =
        let name = Regex.Replace(string (Path.GetFileName read.Path), @"[*?{}\[\]!,]", "?")
        [ $"**/{name}"; $"**/{name}/*" ]

    let publish (path: string) (diagnostics: obj list) =
        notify "textDocument/publishDiagnostics" (json {| uri = uriOf path; diagnostics = Array.ofList diagnostics |})

    /// Reports what is wrong with a program. The last report about a file counts, so one without errors gets an empty one.
    let check (root: string, sources: Project.Source list) =
        let session = workspace.SessionFor sources
        let diagnostic (tags: int list) (fault: Fault) : string * obj =
            let source = fault.Pos |> Option.bind (fun at -> session.SourceOf at.File)
            let path = match source with Some source -> source.Path | None -> sources.Head.Path
            let line, column = match fault.Pos with Some at when source.IsSome -> at.Line, at.Column | _ -> 1, 1
            let text =
                match source with
                | Some source -> (source.Text.Split '\n' |> Array.tryItem (line - 1) |> Option.defaultValue "").TrimEnd '\r'
                | None -> ""
            // The word or the symbol at the place.
            let length =
                match Tokens.ofLine text |> List.tryFind (fun t -> t.Column = column) with
                | Some token -> token.Text.Length
                | None -> 1
            let link =
                match explanations.Value.TryGetValue fault.Rule with
                | true, link -> Some(json {| href = link |})
                | _ -> None
            path,
            json
                {| range = range { Path = path; From = { Line = line; Column = column }; To = { Line = line; Column = column + length } }
                   severity = 1
                   code = Compiler.identifier fault.Rule
                   codeDescription = optional link
                   source = "i"
                   tags = List.toArray tags
                   message = Modules.display fault.Message |}
        let found =
            try
                let program = session.Analyze(sources, proceed = (fun () -> queue.Count = 0), waiting = patience)
                watch (List.collect patternsOf program.Reads)
                // Tag 1 marks what is not needed, which an editor fades.
                [ for fault in program.Faults -> diagnostic [] fault
                  for fault in program.Unused -> diagnostic [ 1 ] fault ]
            with Compiler.Rejected faults -> List.map (diagnostic []) faults
        let files = List.groupBy fst found
        let before = match published.TryGetValue root with | true, files -> files | _ -> Set.empty
        for path, diagnostics in files do publish path (List.map snd diagnostics)
        for path in before - set (List.map fst files) do publish path []
        // A file that is open gets a report also if nothing is wrong.
        for source in sources do
            if workspace.IsOpen source.Path && not (List.exists (fst >> (=) source.Path) files) && not (before.Contains source.Path) then
                publish source.Path []
        published[root] <- set (List.map fst files)

    let checkAll () =
        let programs =
            try workspace.Programs
            with Compiler.Rejected faults ->
                notify "window/showMessage" (json {| ``type`` = 1; message = faults.Head.Message |})
                []
        for root in List.ofSeq published.Keys do
            if not (List.exists (fst >> (=) root) programs) then
                for path in published[root] do publish path []
                published.Remove root |> ignore
        List.iter check programs

    /// Runs what the editor asks for. The compiler is recursive, so the thread has a large stack.
    let work () =
        while true do
            let mutable next = Unchecked.defaultof<unit -> unit>
            if queue.TryTake(&next, (if changed then Pause else Timeout.Infinite)) then next ()
            else
                try
                    checkAll ()
                    changed <- false
                with
                | :? OperationCanceledException -> ()
                | e ->
                    changed <- false
                    eprintfn "%O" e

    do Thread(work, 256 * 1024 * 1024, IsBackground = true).Start()

    /// Answers a request after those before it. An answer that nobody waits for is not looked up.
    let ask (token: CancellationToken) (answer: unit -> objnull) : Task<objnull> =
        let result = TaskCompletionSource<objnull>(TaskCreationOptions.RunContinuationsAsynchronously)
        queue.Add(fun () ->
            if token.IsCancellationRequested then result.SetCanceled token
            else
                try result.SetResult(answer ())
                with
                | Refused message -> result.SetException(LocalRpcException(message, ErrorCode = -32803))
                // The program is being changed, and cannot be read now. Its errors are reported.
                | Compiler.Rejected _
                | :? IOException -> result.SetResult null
                | e ->
                    eprintfn "%O" e
                    result.SetResult null)
        result.Task

    /// Takes a change of the files.
    let update (change: unit -> unit) =
        queue.Add(fun () ->
            change ()
            changed <- true)

    let documentOf (p: JToken) = pathOf (nonNull ((nonNull p["textDocument"]).Value<string>("uri")))
    let placeOf (p: JToken) = { Line = int (string (nonNull p["line"])) + 1; Column = int (string (nonNull p["character"])) + 1 }

    /// Answers a request about a file, or about a place in it.
    let about (p: JToken) (token: CancellationToken) (answer: View -> objnull) =
        ask token (fun () -> match workspace.View(documentOf p) with Some view -> answer view | None -> null)
    let aboutPlace (p: JToken) (token: CancellationToken) (answer: View -> Place -> objnull) =
        about p token (fun view -> answer view (placeOf (nonNull p["position"])))

    [<JsonRpcMethod("initialize", UseSingleObjectParameterDeserialization = true)>]
    member _.Initialize(p: JToken) : obj =
        let folders =
            match p.SelectToken "workspaceFolders" with
            | :? JArray as folders -> [ for folder in folders -> pathOf (nonNull (folder.Value<string>("uri"))) ]
            | _ ->
                match p.SelectToken "rootUri" with
                | null -> []
                | uri when uri.Type = JTokenType.String -> [ pathOf (string uri) ]
                | _ -> []
        workspace.Folders <- folders |> List.filter Directory.Exists
        runs <- isTrue (p.SelectToken "initializationOptions.runs") false
        json
            {| capabilities =
                {| textDocumentSync = {| openClose = true; change = 1; save = true |}
                   completionProvider = {| triggerCharacters = [| "."; "#"; "/" |]; resolveProvider = true |}
                   signatureHelpProvider = {| triggerCharacters = [| "("; "," |] |}
                   hoverProvider = true
                   definitionProvider = true
                   referencesProvider = true
                   documentHighlightProvider = true
                   documentSymbolProvider = true
                   workspaceSymbolProvider = true
                   renameProvider = {| prepareProvider = true |}
                   codeActionProvider = {| codeActionKinds = [| "quickfix"; "source.organizeImports" |] |}
                   codeLensProvider = {| resolveProvider = false |}
                   inlayHintProvider = true
                   semanticTokensProvider =
                    {| legend = {| tokenTypes = tokenTypes; tokenModifiers = [| "declaration" |] |}
                       full = true |}
                   documentFormattingProvider = true
                   workspace =
                    {| workspaceFolders = {| supported = true; changeNotifications = true |}
                       fileOperations =
                        {| willRename =
                            {| filters =
                                [| {| scheme = "file"; pattern = {| glob = "**/*.i"; matches = "file" |} |}
                                   {| scheme = "file"; pattern = {| glob = "**/src/**"; matches = "folder" |} |} |] |} |} |} |}
               serverInfo = {| name = "i"; version = version |} |}

    [<JsonRpcMethod("initialized", UseSingleObjectParameterDeserialization = true)>]
    member _.Initialized(_: JToken) =
        // On the thread that also adds the files that programs read.
        queue.Add(fun () -> watch [ "**/*.i"; "**/i.toml"; "**/i.lock"; $"**/{Build.NuGetLockName}" ])

    [<JsonRpcMethod("workspace/didChangeWatchedFiles", UseSingleObjectParameterDeserialization = true)>]
    member _.DidChangeWatchedFiles(_: JToken) = update ignore

    [<JsonRpcMethod("workspace/didChangeWorkspaceFolders", UseSingleObjectParameterDeserialization = true)>]
    member _.DidChangeWorkspaceFolders(p: JToken) =
        let folders (name: string) =
            [ for folder in nonNull (p.SelectToken("event." + name)) -> pathOf (nonNull (folder.Value<string>("uri"))) ]
        let added, removed = folders "added", folders "removed"
        update (fun () -> workspace.Folders <- List.except removed workspace.Folders @ added)

    [<JsonRpcMethod("textDocument/didOpen", UseSingleObjectParameterDeserialization = true)>]
    member _.DidOpen(p: JToken) =
        let path = documentOf p
        let text = nonNull ((nonNull p["textDocument"]).Value<string>("text"))
        update (fun () -> workspace.Open(path, text))

    [<JsonRpcMethod("textDocument/didChange", UseSingleObjectParameterDeserialization = true)>]
    member _.DidChange(p: JToken) =
        let path = documentOf p
        let text = nonNull ((nonNull (nonNull p["contentChanges"]).Last).Value<string>("text"))
        update (fun () -> workspace.Open(path, text))

    [<JsonRpcMethod("textDocument/didSave", UseSingleObjectParameterDeserialization = true)>]
    member _.DidSave(_: JToken) = update ignore

    [<JsonRpcMethod("textDocument/didClose", UseSingleObjectParameterDeserialization = true)>]
    member _.DidClose(p: JToken) =
        let path = documentOf p
        update (fun () -> workspace.Close path)

    /// Replaces the document with its one layout. A document that does not parse is left as it is.
    [<JsonRpcMethod("textDocument/formatting", UseSingleObjectParameterDeserialization = true)>]
    member _.Formatting(p: JToken, token: CancellationToken) =
        ask token (fun () ->
            let path = documentOf p
            json [| for edit in laidOut path (workspace.Text path) -> textEdit edit |])

    [<JsonRpcMethod("textDocument/hover", UseSingleObjectParameterDeserialization = true)>]
    member _.Hover(p: JToken, token: CancellationToken) =
        aboutPlace p token (fun view at ->
            match hover view at with
            | None -> null
            | Some found ->
                json
                    {| contents = markdown found.Language found.Code found.Text
                       range = optional (found.Range |> Option.map (range >> json)) |})

    [<JsonRpcMethod("textDocument/definition", UseSingleObjectParameterDeserialization = true)>]
    member _.Definition(p: JToken, token: CancellationToken) =
        aboutPlace p token (fun view at -> match definition view at with Some place -> location place | None -> null)

    [<JsonRpcMethod("textDocument/references", UseSingleObjectParameterDeserialization = true)>]
    member _.References(p: JToken, token: CancellationToken) =
        let definitions = isTrue (p.SelectToken "context.includeDeclaration") true
        ask token (fun () ->
            json [| for place in references workspace (documentOf p) (placeOf (nonNull p["position"])) definitions -> location place |])

    [<JsonRpcMethod("textDocument/documentHighlight", UseSingleObjectParameterDeserialization = true)>]
    member _.Highlight(p: JToken, token: CancellationToken) =
        // Kind 2 is a place that reads a name, and 3 one that writes it.
        aboutPlace p token (fun view at ->
            json [| for place, defines in highlights view at -> {| range = range place; kind = (if defines then 3 else 2) |} |])

    [<JsonRpcMethod("textDocument/prepareRename", UseSingleObjectParameterDeserialization = true)>]
    member _.PrepareRename(p: JToken, token: CancellationToken) =
        aboutPlace p token (fun view at ->
            let place, name = renamed view at
            json {| range = range place; placeholder = name |})

    [<JsonRpcMethod("textDocument/rename", UseSingleObjectParameterDeserialization = true)>]
    member _.Rename(p: JToken, token: CancellationToken) =
        let name = nonNull (p.Value<string>("newName"))
        ask token (fun () -> json (workspaceEdit (rename workspace (documentOf p) (placeOf (nonNull p["position"])) name)))

    /// A module has the path of its file, so its imports follow the file.
    [<JsonRpcMethod("workspace/willRenameFiles", UseSingleObjectParameterDeserialization = true)>]
    member _.WillRenameFiles(p: JToken, token: CancellationToken) =
        let files =
            [ for file in nonNull p["files"] ->
                  pathOf (nonNull (file.Value<string>("oldUri"))), pathOf (nonNull (file.Value<string>("newUri"))) ]
        ask token (fun () -> json (workspaceEdit [ for before, after in files do yield! moved workspace before after ]))

    [<JsonRpcMethod("textDocument/completion", UseSingleObjectParameterDeserialization = true)>]
    member _.Completion(p: JToken, token: CancellationToken) =
        aboutPlace p token (fun view at ->
            let place, found, isIncomplete = complete view at
            offered <- Array.ofList found
            let item (number: int) (s: Suggestion) =
                {| label = s.Name
                   labelDetails = optional (if s.Module = "" then None else Some(json {| description = s.Module |}))
                   kind = completionKind s.Kind
                   sortText = $"{s.Rank}{s.Name}"
                   filterText = s.Name
                   textEdit = {| range = range place; newText = s.Insert |}
                   additionalTextEdits = [| for edit in s.Edits -> textEdit edit |]
                   data = number |}
            json {| isIncomplete = isIncomplete; items = Array.mapi item offered |})

    [<JsonRpcMethod("completionItem/resolve", UseSingleObjectParameterDeserialization = true)>]
    member _.Resolve(item: JToken, token: CancellationToken) =
        ask token (fun () ->
            match Array.tryItem (int (string (nonNull item["data"]))) offered with
            | Some s when s.Name = string (nonNull item["label"]) ->
                let add (name: string) (text: string) (value: string -> obj) =
                    if text <> "" then item[name] <- JToken.FromObject(value text)
                add "detail" s.Detail.Value json
                add "documentation" s.Docs.Value (fun text -> json (markdown "" "" text))
            | _ -> ()
            item)

    [<JsonRpcMethod("textDocument/signatureHelp", UseSingleObjectParameterDeserialization = true)>]
    member _.SignatureHelp(p: JToken, token: CancellationToken) =
        aboutPlace p token (fun view at ->
            match signature view at with
            | None -> null
            | Some(shapes, active) ->
                json
                    {| signatures =
                        [| for shape in shapes ->
                               {| label = shape.Text
                                  parameters = [| for first, last in shape.Parameters -> {| label = [| first; last |] |} |]
                                  // A number past the end marks no parameter.
                                  activeParameter = defaultArg shape.Active shape.Parameters.Length |} |]
                       activeSignature = active |})

    [<JsonRpcMethod("textDocument/documentSymbol", UseSingleObjectParameterDeserialization = true)>]
    member _.DocumentSymbol(p: JToken, token: CancellationToken) =
        let rec entry (o: Outline) : obj =
            json
                {| name = o.Name
                   detail = o.Detail
                   kind = symbolKind o.Kind
                   range = range o.Whole
                   selectionRange = range o.Selection
                   children = [| for child in o.Children -> entry child |] |}
        about p token (fun view -> json [| for o in outline view -> entry o |])

    [<JsonRpcMethod("workspace/symbol", UseSingleObjectParameterDeserialization = true)>]
    member _.WorkspaceSymbol(p: JToken, token: CancellationToken) =
        ask token (fun () ->
            json
                [| for name, kind, from, place in search workspace (string (p.Value<string>("query"))) ->
                       {| name = name; kind = symbolKind kind; containerName = from; location = location place |} |])

    [<JsonRpcMethod("textDocument/semanticTokens/full", UseSingleObjectParameterDeserialization = true)>]
    member _.SemanticTokens(p: JToken, token: CancellationToken) =
        about p token (fun view ->
            let mutable line, column = 1, 1
            // Each token is relative to the one before it.
            json
                {| data =
                    [| for at, length, kind, defines in colors view do
                           yield at.Line - line
                           yield (if at.Line = line then at.Column - column else at.Column - 1)
                           yield length
                           yield tokenType kind
                           yield (if defines then 1 else 0)
                           line <- at.Line
                           column <- at.Column |] |})

    [<JsonRpcMethod("textDocument/inlayHint", UseSingleObjectParameterDeserialization = true)>]
    member _.InlayHint(p: JToken, token: CancellationToken) =
        let line (name: string) = int (string (nonNull (p.SelectToken $"range.{name}.line"))) + 1
        about p token (fun view ->
            json
                [| for at, text in hints view (line "start") (line "end") ->
                       {| position = position at
                          label = " : " + (if text.Length <= 60 then text else text.Substring(0, 57) + "...")
                          kind = 1
                          tooltip = optional (if text.Length <= 60 then None else Some(json (markdown "i" text ""))) |} |])

    [<JsonRpcMethod("textDocument/codeAction", UseSingleObjectParameterDeserialization = true)>]
    member _.CodeAction(p: JToken, token: CancellationToken) =
        let at (name: string) = placeOf (nonNull (p.SelectToken("range." + name)))
        let only =
            match p.SelectToken "context.only" with
            | :? JArray as kinds -> [ for kind in kinds -> string kind ]
            | _ -> [ "quickfix" ]
        let wants (kind: string) = only |> List.exists (fun o -> kind = o || kind.StartsWith(o + ".", StringComparison.Ordinal))
        about p token (fun view ->
            json
                [| if wants "quickfix" then
                       for fix in fixes view (at "start") (at "end") do
                           yield json {| title = fix.Title; kind = "quickfix"; edit = workspaceEdit fix.Changes |}
                   if wants "source.organizeImports" then
                       match organize view with
                       | [] -> ()
                       | edits ->
                           yield json {| title = "Remove unused imports"; kind = "source.organizeImports"; edit = workspaceEdit edits |} |])

    [<JsonRpcMethod("textDocument/codeLens", UseSingleObjectParameterDeserialization = true)>]
    member _.CodeLens(p: JToken, token: CancellationToken) =
        if not runs then ask token (fun () -> json [||])
        else
            about p token (fun view ->
                json
                    [| for place, title, arguments in Editor.runs view ->
                           {| range = range place; command = {| title = title; command = "i.run"; arguments = Array.ofList arguments |} |} |])

    [<JsonRpcMethod("shutdown")>]
    member _.Shutdown() : objnull =
        closing <- true
        null

    // With its type written, because 'exit' alone would make the method generic, which no notification can call.
    [<JsonRpcMethod("exit")>]
    member _.Exit() : unit = exit (if closing then 0 else 1)

/// Serves one editor until it closes the connection.
let serve () : int =
    let input = Console.OpenStandardInput()
    let output = Console.OpenStandardOutput()
    // Code that runs while the program compiles must not write into the protocol.
    Console.SetOut Console.Error
    use formatter = new JsonMessageFormatter()
    formatter.JsonSerializer.NullValueHandling <- NullValueHandling.Ignore
    use handler = new HeaderDelimitedMessageHandler(output, input, formatter)
    use rpc = new JsonRpc(handler)
    rpc.AddLocalRpcTarget(Server rpc)
    rpc.StartListening()
    rpc.Completion.Wait()
    0
