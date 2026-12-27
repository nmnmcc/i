// SPDX-License-Identifier: GPL-3.0-or-later

/// Starts 'i lsp' and talks to it as an editor does.
module I.Tests.LanguageServerTests

open System
open System.Collections.Concurrent
open System.Diagnostics
open System.IO
open Newtonsoft.Json.Linq
open StreamJsonRpc
open Xunit

type Editor() =
    let reported = new BlockingCollection<JToken>()
    let patterns = ConcurrentQueue<string>()

    /// The server asks to be told about files that change.
    [<JsonRpcMethod("client/registerCapability", UseSingleObjectParameterDeserialization = true)>]
    member _.Register(p: JToken) : objnull =
        for watcher in p.SelectTokens "registrations[*].registerOptions.watchers[*].globPattern" do patterns.Enqueue(string watcher)
        null

    /// The patterns of these files.
    member _.Patterns = List.ofSeq patterns

    [<JsonRpcMethod("textDocument/publishDiagnostics", UseSingleObjectParameterDeserialization = true)>]
    member _.Publish(p: JToken) = reported.Add p

    /// The diagnostics of the next report.
    member _.Next() : JToken list =
        let mutable report = JValue.CreateNull() :> JToken
        Assert.True(reported.TryTake(&report, TimeSpan.FromSeconds 60.0), "The server did not report diagnostics.")
        [ for d in nonNull report.["diagnostics"] -> d ]

let private json (value: 'a) : obj = nonNull (box value)

let private source =
    """twice = (n : Int) { n * 2 }
--- csharp
public static long Quadruple(long n) => I.Twice(I.Twice(n));
public static int Size(string s) => s.Length;
--- fsharp
let shout (text: string) = text.ToUpperInvariant()
--- i
main = () { print(show(quadruple(1))) }
"""

/// Runs a test with the server, the directory of the files that are open, and functions for requests and notifications.
/// The server has these environment variables besides those of the test.
let private serveWith
    (variables: (string * string) list)
    (test: Process -> DirectoryInfo -> Editor -> (string -> obj -> JToken) -> (string -> obj -> unit) -> unit)
    =
    let directory = Directory.CreateTempSubdirectory "i-lsp-"
    let start =
        ProcessStartInfo(
            "dotnet", [ Path.Combine(AppContext.BaseDirectory, "i.dll"); "lsp" ],
            RedirectStandardInput = true, RedirectStandardOutput = true)
    for name, value in variables do start.Environment[name] <- value
    use server = nonNull (Process.Start start)
    try
        let editor = Editor()
        use formatter = new JsonMessageFormatter()
        use handler = new HeaderDelimitedMessageHandler(server.StandardInput.BaseStream, server.StandardOutput.BaseStream, formatter)
        use rpc = new JsonRpc(handler)
        rpc.AddLocalRpcTarget editor
        rpc.StartListening()
        let request (name: string) (parameters: obj) : JToken =
            let task = rpc.InvokeWithParameterObjectAsync<JToken>(name, parameters)
            Assert.True(task.Wait(TimeSpan.FromSeconds 60.0), $"No answer to '{name}'.")
            task.Result
        let notify (name: string) (parameters: obj) =
            (rpc.NotifyWithParameterObjectAsync(name, parameters)).Wait()
        test server directory editor request notify
    finally
        server.Kill()
        directory.Delete(recursive = true)

let private serve test = serveWith [] test

[<Fact>]
let ``The language server answers in i code and in regions`` () =
    serve (fun _ directory editor request notify ->
        let uri = Uri(Path.Combine(directory.FullName, "a.i")).AbsoluteUri
        let at (line: int) (character: int) =
            json {| textDocument = {| uri = uri |}; position = {| line = line; character = character |} |}
        let fixed' = source.Replace("public static int Size(string s) => s.Length;", "public static long Size(string s) => s.Length;")
        let lines = fixed'.Split '\n'
        /// The position of a text in a line of the corrected source, counted from 0.
        let find (line: int) (text: string) = lines[line].IndexOf(text, StringComparison.Ordinal)

        request "initialize" (json {| initializationOptions = {| runs = true |} |}) |> ignore
        notify "initialized" (json {| |})
        notify "textDocument/didOpen" (json {| textDocument = {| uri = uri; text = source |} |})
        // 'Size' returns an 'int', which has no i type.
        let diagnostics = editor.Next()
        let diagnostic = List.exactlyOne diagnostics
        Assert.Contains("Size", diagnostic.Value<string>("message") |> nonNull)
        // The error leads to the section that explains it.
        let link = string (diagnostic.SelectToken "codeDescription.href")
        Assert.EndsWith("/SPEC.md#62--types", link)

        notify "textDocument/didChange" (json {| textDocument = {| uri = uri |}; contentChanges = [| {| text = fixed' |} |] |})
        Assert.Empty(editor.Next())

        // Members of a string in C#, and in F#.
        let labels line character =
            [ for item in nonNull (request "textDocument/completion" (at line character)).["items"] -> item.Value<string>("label") |> nonNull ]
        Assert.Contains("Length", labels 3 (find 3 "Length;"))
        Assert.Contains("ToUpperInvariant", labels 5 (find 5 "ToUpperInvariant"))

        let hover line character =
            (nonNull (request "textDocument/hover" (at line character)).["contents"]).Value<string>("value") |> nonNull
        Assert.Contains("string s", hover 3 (find 3 "s.Length"))
        Assert.Contains("string", hover 5 (find 5 "text.To"))
        Assert.Contains("twice : (n : Int) -> Int", hover 0 0)

        // From C# to the i definition that the region calls.
        let line (result: JToken) = int (string (nonNull (nonNull (nonNull result["range"]).["start"]).["line"]))
        Assert.Equal(0, line (request "textDocument/definition" (at 2 (find 2 "Twice("))))

        // From there to both calls, and to the definition.
        let references =
            json
                {| textDocument = {| uri = uri |}
                   position = {| line = 0; character = 0 |}
                   context = {| includeDeclaration = true |} |}
        Assert.Equal<int list>([ 0; 2; 2 ], [ for place in request "textDocument/references" references -> line place ])

        // What is offered in i code tells more when somebody looks at it.
        let offered = nonNull (request "textDocument/completion" (at 7 (find 7 "quadruple" + 1))).["items"]
        let item = offered |> Seq.find (fun item -> item.Value<string>("label") = "twice")
        Assert.Equal("(n : Int) -> Int", (request "completionItem/resolve" item).Value<string>("detail"))

        // Each token has five numbers.
        let colors = nonNull (request "textDocument/semanticTokens/full" (json {| textDocument = {| uri = uri |} |})).["data"]
        Assert.Equal<int list>([ 0; 0; 5; 2; 1; 0; 9; 1; 4; 1 ], [ for number in Seq.truncate 10 colors -> int (string number) ])

        // The program can be started from its entry point.
        let lens = Seq.exactlyOne (request "textDocument/codeLens" (json {| textDocument = {| uri = uri |} |}))
        Assert.Equal("Run", string (lens.SelectToken "command.title"))
        Assert.Equal<string list>(
            [ "run"; Path.Combine(directory.FullName, "a.i") ],
            [ for argument in nonNull (lens.SelectToken "command.arguments") -> string argument ])

        // A name that cannot change says why.
        let rename = json {| textDocument = {| uri = uri |}; position = {| line = 0; character = 0 |}; newName = "main" |}
        let refused = Assert.Throws<AggregateException>(fun () -> request "textDocument/rename" rename |> ignore)
        Assert.True(refused.Message.Contains "defined more than once", refused.Message)

        notify "textDocument/didChange" (json {| textDocument = {| uri = uri |}; contentChanges = [| {| text = "main = () {\n      print( \"a\" )\n}\n" |} |] |})
        editor.Next() |> ignore
        let edits = request "textDocument/formatting" (json {| textDocument = {| uri = uri |} |})
        Assert.Equal("\tprint(\"a\")\n", (nonNull (Seq.exactlyOne edits).["newText"]).Value<string>()))

/// The editor is asked for changes of the files that a program has read while it was compiled.
[<Fact>]
let ``The language server notices a file that a program has read`` () =
    serve (fun _ directory editor request notify ->
        let uri = Uri(Path.Combine(directory.FullName, "a.i")).AbsoluteUri
        let source =
            "(\n\t(#Files) = std/system/files,\n)\n\ntext = (path : String) <- (files : #Files) -> String { files.read(path) }\n"
            + "note = @text(\"note.txt\")\nmain = () { print(note) }\n"
        request "initialize" (json {| |}) |> ignore
        notify "initialized" (json {| |})
        notify "textDocument/didOpen" (json {| textDocument = {| uri = uri; text = source |} |})
        let missing = List.exactlyOne (editor.Next())
        Assert.StartsWith("'text' failed while the program compiled: #NotFound(", missing.Value<string>("message") |> nonNull)
        Assert.Contains("**/note.txt", editor.Patterns)
        Assert.Contains("**/i.lock", editor.Patterns)
        Assert.Contains("**/packages.lock.json", editor.Patterns)
        let file = Path.Combine(directory.FullName, "note.txt")
        let changed (kind: int) =
            notify "workspace/didChangeWatchedFiles" (json {| changes = [| {| uri = Uri(file).AbsoluteUri; ``type`` = kind |} |] |})
        File.WriteAllText(file, "a")
        changed 1
        Assert.Empty(editor.Next())
        File.Delete file
        changed 3
        Assert.Single(editor.Next()) |> ignore)

[<Fact>]
let ``The language server exits when the editor asks it to`` () =
    serve (fun server _ _ request notify ->
        request "initialize" (json {| |}) |> ignore
        notify "initialized" (json {| |})
        // Both without parameters, as editors send them.
        request "shutdown" Unchecked.defaultof<obj> |> ignore
        notify "exit" Unchecked.defaultof<obj>
        Assert.True(server.WaitForExit(TimeSpan.FromSeconds 30.0), "The server goes on after 'exit'.")
        Assert.Equal(0, server.ExitCode))

[<Fact>]
let ``A change stops a macro that does not end`` () =
    serve (fun _ directory editor request notify ->
        let uri = Uri(Path.Combine(directory.FullName, "a.i")).AbsoluteUri
        let hung = "forever = (written : #Syntax) -> #Syntax { forever(written) }\nx = @forever(1)\nmain = () { print(show(x)) }\n"
        request "initialize" (json {| |}) |> ignore
        notify "initialized" (json {| |})
        notify "textDocument/didOpen" (json {| textDocument = {| uri = uri; text = hung |} |})
        // Long enough for the macro to run. Its end would be reported as an error, so what comes next is of the change.
        Threading.Thread.Sleep 3000
        let fixed' = "main = () { () }\n"
        notify "textDocument/didChange" (json {| textDocument = {| uri = uri |}; contentChanges = [| {| text = fixed' |} |] |})
        Assert.Empty(editor.Next()))

/// What the cache holds is shared by programs, and checked by its hash, so no editor changes it.
[<Fact>]
let ``A name of a package of a git repository cannot change`` () =
    let cache = Directory.CreateTempSubdirectory "i-cache-"
    try
        // A '/' at the end names the same cache.
        serveWith [ "I_PACKAGES", cache.FullName + string Path.DirectorySeparatorChar ] (fun _ directory editor request notify ->
            let write (root: string) (name: string) (text: string) =
                let path = Path.Combine(root, name)
                Directory.CreateDirectory(string (Path.GetDirectoryName path)) |> ignore
                File.WriteAllText(path, text)
            let digits = String.replicate 64 "1"
            let package = $"colors-{digits}"
            write cache.FullName $"{package}/i.toml" "name = \"colors\"\n"
            write cache.FullName $"{package}/src/colors.i" "(\n\tred,\n)\n\nred = () { \"red\" }\n"
            write directory.FullName "i.toml" "name = \"app\"\n\n[dependencies]\ncolors = { git = \"https://example.com/colors\", version = \"^1.0.0\" }\n"
            let commit = String.replicate 40 "a"
            write directory.FullName "i.lock"
                $"version = 1\n\n[[package]]\nname = \"colors\"\ngit = \"https://example.com/colors\"\nversion = \"1.0.0\"\ncommit = \"{commit}\"\nhash = \"sha256:{digits}\"\n"
            let main = "(\n\tcolors/colors,\n)\n\nmain = () { print(colors.red()) }\n"
            write directory.FullName "src/main.i" main
            let uri = Uri(Path.Combine(directory.FullName, "src", "main.i")).AbsoluteUri
            request "initialize" (json {| |}) |> ignore
            notify "initialized" (json {| |})
            notify "textDocument/didOpen" (json {| textDocument = {| uri = uri; text = main |} |})
            Assert.Empty(editor.Next())
            let rename =
                json
                    {| textDocument = {| uri = uri |}
                       position = {| line = 4; character = main.Split('\n').[4].IndexOf("red", StringComparison.Ordinal) |}
                       newName = "blue" |}
            let refused = Assert.Throws<AggregateException>(fun () -> request "textDocument/rename" rename |> ignore)
            Assert.True(refused.Message.Contains "comes from a git repository", refused.Message))
    finally cache.Delete(recursive = true)
