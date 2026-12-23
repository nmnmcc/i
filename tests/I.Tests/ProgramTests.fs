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

[<Fact>]
let ``A project compiles the modules of its packages`` () =
    let project = Project.load (Support.pathOf "examples/project")
    let code, output, errors = Support.run (Support.compileValid [] project.Sources)
    Assert.Equal((0, "12.0\n#Square(side = 2.0)\n", ""), (code, output, errors))

[<Fact>]
let ``A diagnostic has the MSBuild format`` () =
    let sources = [ Compiler.script "a.i" "x = 1\ny = x + \"s\"" ]
    let error = Assert.Throws<CompileError>(fun () -> Compiler.compile "test" [] sources |> ignore)
    match error :> exn with
    | CompileError(rule, message, pos) ->
        Assert.StartsWith("a.i(2,7): error I0405: ", Compiler.render sources rule message pos)
    | _ -> failwith "Unexpected exception."
