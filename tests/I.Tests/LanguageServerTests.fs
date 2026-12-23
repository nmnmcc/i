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
--- C#
public static long Quadruple(long n) => I.Twice(I.Twice(n));
public static int Size(string s) => s.Length;
--- F#
let shout (text: string) = text.ToUpperInvariant()
--- i
main = () { print(show(quadruple(1))) }
"""

[<Fact>]
let ``The language server answers in i code and in regions`` () =
    let directory = Directory.CreateTempSubdirectory "i-lsp-"
    let start =
        ProcessStartInfo(
            "dotnet", [ Path.Combine(AppContext.BaseDirectory, "i.dll"); "lsp" ],
            RedirectStandardInput = true, RedirectStandardOutput = true)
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
        let uri = Uri(Path.Combine(directory.FullName, "a.i")).AbsoluteUri
        let at (line: int) (character: int) =
            json {| textDocument = {| uri = uri |}; position = {| line = line; character = character |} |}
        let fixed' = source.Replace("public static int Size(string s) => s.Length;", "public static long Size(string s) => s.Length;")
        let lines = fixed'.Split '\n'
        /// The position of a text in a line of the corrected source, counted from 0.
        let find (line: int) (text: string) = lines[line].IndexOf(text, StringComparison.Ordinal)

        request "initialize" (json {| |}) |> ignore
        notify "textDocument/didOpen" (json {| textDocument = {| uri = uri; text = source |} |})
        // 'Size' returns an 'int', which has no i type.
        let diagnostics = editor.Next()
        Assert.Contains("Size", (List.exactlyOne diagnostics).Value<string>("message") |> nonNull)

        notify "textDocument/didChange" (json {| textDocument = {| uri = uri |}; contentChanges = [| {| text = fixed' |} |] |})
        Assert.Empty(editor.Next())

        // Members of a string in C#, and in F#.
        let labels line character =
            [ for item in request "textDocument/completion" (at line character) -> item.Value<string>("label") |> nonNull ]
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

        notify "textDocument/didChange" (json {| textDocument = {| uri = uri |}; contentChanges = [| {| text = "main = () {\n      print( \"a\" )\n}\n" |} |] |})
        editor.Next() |> ignore
        let edits = request "textDocument/formatting" (json {| textDocument = {| uri = uri |} |})
        Assert.Equal("main = () {\n\tprint(\"a\")\n}\n", (nonNull (Seq.exactlyOne edits).["newText"]).Value<string>())
    finally
        server.Kill()
        directory.Delete(recursive = true)
