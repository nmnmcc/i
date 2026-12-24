// SPDX-License-Identifier: GPL-3.0-or-later

/// Compiles, verifies, and runs each program in tests/run, which is one file with a '.out' file, and each project in
/// examples, which has an 'expected.out' file.
module I.Tests.ProgramTests

open System
open System.IO
open Xunit
open I.Compiler

let programs =
    TheoryData<string>(
        [| for path in Directory.GetFiles(Support.pathOf "tests/run", "*.i") |> Array.sort do
               yield $"tests/run/{Path.GetFileName path}"
           for path in Directory.GetDirectories(Support.pathOf "examples") |> Array.sort do
               yield $"examples/{Path.GetFileName path}" |])

let private sources (program: string) =
    let path = Support.pathOf program
    if Directory.Exists path then (Project.load false path).Sources
    else [ Project.file path ]

let private expected (program: string) =
    let path = Support.pathOf program
    if Directory.Exists path then Path.Combine(path, "expected.out")
    else string (Path.ChangeExtension(path, ".out"))

[<Theory; MemberData(nameof programs)>]
let ``A program produces the expected output`` (program: string) =
    let code, output, errors = Support.run (Support.compileValid [] (sources program))
    let actual = output + errors + (if code = 0 then "" else $"exit {code}\n")
    if Environment.GetEnvironmentVariable "I_ACCEPT" = "1" then File.WriteAllText(expected program, actual)
    else Assert.Equal(File.ReadAllText(expected program), actual)

/// Compiles a program in the release configuration, which must behave as the debug one does.
[<Theory; MemberData(nameof programs)>]
let ``A release build produces the expected output`` (program: string) =
    Support.register ()
    let image = Compiler.compile Compiler.Release Verifier.AssemblyName [] (sources program)
    Assert.Empty(Verifier.verify image)
    let code, output, errors = Support.run image
    let actual = output + errors + (if code = 0 then "" else $"exit {code}\n")
    Assert.Equal(File.ReadAllText(expected program), actual)

/// A runtime error names the places in the source, also in a function that has been called often.
[<Fact>]
let ``A runtime error names its places`` () =
    let text =
        "divide = (a : Int, b : Int) -> Int {\n\tq = a / b\n\tq\n}\n"
        + "count = (n : Int, total : Int) -> Int {\n\tv = divide(100, n)\n\tcount(n - 1, total + v)\n}\n"
        + "main = () { print(show(count(100000, 0))) }\n"
    let code, _, errors = Support.run (Support.compileValid [] [ Project.script "loop.i" text ])
    Assert.NotEqual(0, code)
    Assert.Contains("Attempted to divide by zero.", errors)
    Assert.Contains("loop.i(2,", errors)
    Assert.Contains("loop.i(6,", errors)
    Assert.Contains("loop.i(9,", errors)

/// The arguments have places of their own, and the last of them is not that of the call.
[<Theory>]
[<InlineData("divide(\n\t\tdouble(1),\n\t\tdouble(0),\n\t)")>]
[<InlineData("arrays.at(arrays.of(divide), 0)(\n\t\tdouble(1),\n\t\tdouble(0),\n\t)")>]
[<InlineData("double(1) / {\n\t\tdouble(\n\t\t\t0,\n\t\t)\n\t}")>]
let ``A call that takes several lines has the place of its first`` (call: string) =
    let text =
        "divide = (a : Int, b : Int) -> Int { a / b }\n\ndouble = (n : Int) -> Int { n * 2 }\n\n"
        + $"main = () {{\n\tresult = {call}\n\tprint(show(result))\n}}\n"
    let code, _, errors = Support.run (Support.compileValid [] [ Project.script "lines.i" text ])
    Assert.NotEqual(0, code)
    Assert.Contains("lines.i(6,", errors)
    for other in 7..9 do Assert.DoesNotContain($"lines.i({other},", errors)

/// A macro receives its arguments without their places, and they keep them.
[<Fact>]
let ``An error in the argument of a macro has its own place`` () =
    let program (argument: string) =
        [ Project.script "argument.i" $"main = () {{\n\tprint(@if(\n\t\t1 > 2,\n\t\t\"a\",\n\t\tshow({argument}),\n\t))\n}}\n" ]
    let code, _, errors = Support.run (Support.compileValid [] (program "arrays.at(arrays.of(1), 4)"))
    Assert.NotEqual(0, code)
    Assert.Contains("argument.i(5,17)", errors)
    match (Assert.Throws<CompileError>(fun () -> Support.compileValid [] (program "strings.length(2)") |> ignore)) :> exn with
    | CompileError(_, _, Some pos) -> Assert.Equal((5, 22), (pos.Line, pos.Column))
    | _ -> failwith "Unexpected exception."

/// Debug information names no columns beyond 65535, which one long line can reach.
[<Fact>]
let ``A very long line compiles`` () =
    let text = "main = () { print(\"" + String('a', 70000) + "\" <> show(1 + 2)) }\n"
    let code, output, errors = Support.run (Support.compileValid [] [ Project.script "wide.i" text ])
    Assert.Equal((0, ""), (code, errors))
    Assert.EndsWith("a3\n", output)

/// The frame of 'main' is gone when the last thing that it does is a call, so the call of 'main' has its place.
[<Fact>]
let ``An error in the last call of main points at main`` () =
    let text = "a = 1\n\nb = a + 1\n\nmain = () {\n\tprint(show(b))\n\tpanic(\"stop\")\n}\n"
    let code, _, errors = Support.run (Support.compileValid [] [ Project.script "tail.i" text ])
    Assert.NotEqual(0, code)
    Assert.Contains("tail.i(5,", errors)
    Assert.DoesNotContain("tail.i(3,", errors)

[<Fact>]
let ``A function whose service does not fit is told why`` () =
    let text =
        "handler = (request : #Request) -> #Response { http.text(files.read(\"x\")) }\n"
        + "main = () { server.listen(handler, 8080) }\n"
    try
        Support.compileValid [] [ Project.script "handler.i" text ] |> ignore
        Assert.Fail "The program compiled."
    with CompileError(_, raw, _) ->
        // As a user sees it, without what tells apart the definitions of different modules.
        let message = Modules.display raw
        Assert.Contains("'handler' needs #Fail[FileError], but it is called with #Fail[#Response].", message)
        Assert.Contains("such as with 'catch'.", message)

[<Fact>]
let ``The entry point is told which services the host provides`` () =
    let text = "#Timer = (now = () -> Int)\nmain = () <- (timer : #Timer) { _ = timer.now(); () }\n"
    try
        Support.compileValid [] [ Project.script "entry.i" text ] |> ignore
        Assert.Fail "The program compiled."
    with CompileError(_, message, _) ->
        Assert.StartsWith("'main' cannot need #Timer. The host provides only #", message)
        Assert.Contains("#Console", message)
        Assert.DoesNotContain("##", message)

/// A service manager signals the process that it started, which must therefore be the one that runs the program.
[<Fact>]
let ``A signal to 'i run' reaches the program of a project`` () =
    if not (OperatingSystem.IsWindows()) then
        let directory = Directory.CreateTempSubdirectory "i-signal-test-"
        try
            IO.Directory.CreateDirectory(Path.Combine(directory.FullName, "src")) |> ignore
            File.WriteAllText(Path.Combine(directory.FullName, "i.toml"), "name = \"signalled\"\n")
            File.WriteAllText(
                Path.Combine(directory.FullName, "src", "main.i"),
                "main = () { ensure(() { server.listen((_ : #Request) { http.empty() }, 0) }, () { print(\"stopped\") }) }\n")
            let start =
                Diagnostics.ProcessStartInfo(
                    "dotnet", [ Path.Combine(AppContext.BaseDirectory, "i.dll"); "run"; directory.FullName ],
                    RedirectStandardOutput = true, RedirectStandardError = true)
            use program = nonNull (Diagnostics.Process.Start start)
            let output = program.StandardOutput.ReadToEndAsync()
            let mutable listening = false
            while not listening do
                match program.StandardError.ReadLine() with
                | null -> Assert.Fail $"The program ended early: {output.Result}"
                | line -> listening <- line.Contains "Listening on"
            program.Signal Runtime.InteropServices.PosixSignal.SIGTERM |> ignore
            let ended = program.WaitForExit 20000
            if not ended then program.Kill()
            Assert.True(ended, "The program did not end.")
            Assert.Equal((143, "stopped\n"), (program.ExitCode, output.Result))
        finally
            directory.Delete true

/// An example is a project that explains itself and states what it prints.
[<Fact>]
let ``Every example is a project`` () =
    let examples = Support.pathOf "examples"
    let visible = Directory.GetFiles examples |> Array.map (Path.GetFileName >> string) |> Array.filter (fun f -> f[0] <> '.')
    Assert.Equal<string>([ "README.md" ], visible)
    for project in Directory.GetDirectories examples do
        for file in [ "i.toml"; "README.md"; "expected.out" ] do
            Assert.True(File.Exists(Path.Combine(project, file)), $"{project} has no {file}.")

/// Copies an example project to a temporary directory and runs it, which builds it with MSBuild. A build that fails
/// shows the errors of the compiler and runs nothing, not even what an earlier build left. The name of the directory
/// has characters that mean something to MSBuild or to a shell.
[<Fact>]
let ``MSBuild builds a project`` () =
    let temporary = IO.Directory.CreateTempSubdirectory "i-project-"
    // Not on Windows: .NET separates the paths that it loads a program from with semicolons there, so no program runs
    // from a directory whose name has one.
    let semicolon = if OperatingSystem.IsWindows() then "" else ";"
    let directory = temporary.CreateSubdirectory("it's $(here)" + semicolon + " 100%, or not")
    try
        let source = Support.pathOf "examples/packages"
        for file in IO.Directory.GetFiles(source, "*", SearchOption.AllDirectories) do
            let relative = Path.GetRelativePath(source, file)
            if relative.EndsWith(".i", StringComparison.Ordinal) || relative.EndsWith(".toml", StringComparison.Ordinal) then
                let target = Path.Combine(directory.FullName, relative)
                IO.Directory.CreateDirectory(string (Path.GetDirectoryName target)) |> ignore
                File.Copy(file, target)
        let compiler = Path.Combine(AppContext.BaseDirectory, "i.dll")
        let run () =
            let start =
                Diagnostics.ProcessStartInfo(
                    "dotnet", [ compiler; "run"; directory.FullName ],
                    RedirectStandardOutput = true, RedirectStandardError = true)
            let result = Diagnostics.Process.RunAndCaptureText start
            result.ExitStatus.ExitCode, result.StandardOutput, result.StandardError
        let code, output, _ = run ()
        Assert.Equal((0, File.ReadAllText(Path.Combine(source, "expected.out"))), (code, output))
        File.WriteAllText(Path.Combine(directory.FullName, "src", "main.i"), "main = () { print(missing) }\n")
        let code, output, errors = run ()
        Assert.Equal((1, ""), (code, output))
        Assert.Contains("error I0310: The name 'missing' is not defined.", errors)
        Assert.Contains("print(missing)", errors)
    finally
        temporary.Delete true
