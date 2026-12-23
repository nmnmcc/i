// SPDX-License-Identifier: GPL-3.0-or-later

/// Compiles, verifies, and runs each program in tests/run and examples. The output must equal the .out file.
module I.Tests.ProgramTests

open System
open System.IO
open Xunit
open I.Compiler

let programs =
    TheoryData<string>(
        [| for directory in [ "tests/run"; "examples" ] do
               for path in Directory.GetFiles(Support.pathOf directory, "*.i") |> Array.sort do
                   yield $"{directory}/{Path.GetFileName path}" |])

[<Theory; MemberData(nameof programs)>]
let ``A program produces the expected output`` (program: string) =
    let source = Compiler.load (Support.pathOf program)
    let code, output, errors = Support.run (Support.compileValid [] [ source ])
    let actual = output + errors + (if code = 0 then "" else $"exit {code}\n")
    let expected = string (Path.ChangeExtension(Support.pathOf program, ".out"))
    if Environment.GetEnvironmentVariable "I_ACCEPT" = "1" then File.WriteAllText(expected, actual)
    else Assert.Equal(File.ReadAllText expected, actual)

/// Compiles a program in the release configuration, which must behave as the debug one does.
[<Theory; MemberData(nameof programs)>]
let ``A release build produces the expected output`` (program: string) =
    Support.register ()
    let source = Compiler.load (Support.pathOf program)
    let image = Compiler.compile Compiler.Release Verifier.AssemblyName [] [ source ]
    Assert.Empty(Verifier.verify image)
    let code, output, errors = Support.run image
    let actual = output + errors + (if code = 0 then "" else $"exit {code}\n")
    Assert.Equal(File.ReadAllText(string (Path.ChangeExtension(Support.pathOf program, ".out"))), actual)

/// A runtime error names the places in the source, also in a function that has been called often.
[<Fact>]
let ``A runtime error names its places`` () =
    let text =
        "divide = (a : Int, b : Int) -> Int {\n\tq = a / b\n\tq\n}\n"
        + "count = (n : Int, total : Int) -> Int {\n\tv = divide(100, n)\n\tcount(n - 1, total + v)\n}\n"
        + "main = () { print(show(count(100000, 0))) }\n"
    let code, _, errors = Support.run (Support.compileValid [] [ Compiler.script "loop.i" text ])
    Assert.NotEqual(0, code)
    Assert.Contains("Attempted to divide by zero.", errors)
    Assert.Contains("loop.i(2,", errors)
    Assert.Contains("loop.i(6,", errors)
    Assert.Contains("loop.i(9,", errors)

[<Fact>]
let ``A project compiles the modules of its packages`` () =
    let project = Project.load (Support.pathOf "examples/project")
    let code, output, errors = Support.run (Support.compileValid [] project.Sources)
    Assert.Equal((0, "12.0\n#Square(side = 2.0)\n", ""), (code, output, errors))

/// Copies the example project to a temporary directory and runs it, which builds it with MSBuild.
[<Fact>]
let ``MSBuild builds a project`` () =
    let directory = IO.Directory.CreateTempSubdirectory "i-project-"
    try
        let source = Support.pathOf "examples/project"
        for file in IO.Directory.GetFiles(source, "*", SearchOption.AllDirectories) do
            let relative = Path.GetRelativePath(source, file)
            if relative.EndsWith(".i", StringComparison.Ordinal) || relative.EndsWith(".toml", StringComparison.Ordinal) then
                let target = Path.Combine(directory.FullName, relative)
                IO.Directory.CreateDirectory(string (Path.GetDirectoryName target)) |> ignore
                File.Copy(file, target)
        let compiler = Path.Combine(AppContext.BaseDirectory, "i.dll")
        let start =
            Diagnostics.ProcessStartInfo(
                "dotnet", [ compiler; "run" ], WorkingDirectory = directory.FullName,
                RedirectStandardOutput = true, RedirectStandardError = true)
        let result = Diagnostics.Process.RunAndCaptureText start
        Assert.Equal((0, "12.0\n#Square(side = 2.0)\n"), (result.ExitStatus.ExitCode, result.StandardOutput))
    finally directory.Delete(recursive = true)

[<Fact>]
let ``A diagnostic has the MSBuild format`` () =
    let sources = [ Compiler.script "a.i" "x = 1\ny = x + \"s\"" ]
    let error = Assert.Throws<CompileError>(fun () -> Compiler.compile Compiler.Debug "test" [] sources |> ignore)
    match error :> exn with
    | CompileError(rule, message, pos) ->
        Assert.StartsWith("a.i(2,7): error I0405: ", Compiler.render sources rule message pos)
    | _ -> failwith "Unexpected exception."
