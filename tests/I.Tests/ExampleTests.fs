// SPDX-License-Identifier: GPL-3.0-or-later

/// Runs tests/cases.txt. Each accepted example is also compiled, verified, and executed.
module I.Tests.ExampleTests

open System.IO
open System.Text.RegularExpressions
open Xunit
open I.Compiler

type private Kind =
    | Accepted
    | Rejected
    /// Accepted by the compiler, but terminates with an error that contains the given text.
    | Stops of string

type private Example =
    { Rule: string
      Kind: Kind
      /// The rule that must report the error.
      Code: string
      Title: string
      Source: string }

let private examples =
    let text = File.ReadAllText(Support.pathOf "tests/cases.txt")
    [| for block in Regex.Split(text, "(?m)^== ") |> Array.skip 1 do
           let newline = block.IndexOf '\n'
           let header = block.Substring(0, newline).Split(' ', 3)
           let kind = header[1].Split '='
           yield
               { Rule = header[0]
                 Kind =
                   (match kind[0] with
                    | "ok" -> Accepted
                    | "err" -> Rejected
                    | "stop" -> Stops kind[1]
                    | other -> failwith $"Unknown kind '{other}'.")
                 Code = (if kind.Length > 1 then kind[1] else header[0])
                 Title = header[2]
                 Source = block.Substring(newline + 1) } |]

let numbers = TheoryData<int, string>()
for i, e in Array.indexed examples do
    numbers.Add(i, $"{e.Rule} {e.Title}")

/// Definitions that the examples can use, in addition to the library.
let private harness : Project.Source list = [ Project.script "harness.i" "#Timer = (now = () -> Int)" ]

/// A line '//module package/name' starts a module. Every module can import every package of the example.
let private sourcesOf (text: string) : Project.Source list =
    match Regex.Split(text, "(?m)^//module ") with
    | [| script |] -> [ Project.script "example.i" script ]
    | parts ->
        let modules =
            [ for part in Array.skip 1 parts ->
                let newline = part.IndexOf '\n'
                part.Substring(0, newline).Trim(), part.Substring(newline + 1) ]
        let packages = [ for name, _ in modules -> name.Split('/')[0] ] |> List.distinct
        [ for name, body in modules ->
            { Path = name + ".i"; Text = body; Module = name; Packages = packages } ]

/// The modules of each example, for the tests of other tools.
let programs () = [ for e in examples -> sourcesOf e.Source ]

/// Compiles the sources of every example, after a change to each of them, and returns the rule that rejected each first.
let outcomes (change: Project.Source -> Project.Source option) =
    Support.register ()
    [ for e in examples do
          let changed = sourcesOf e.Source |> List.map change
          if List.forall Option.isSome changed then
              let rule =
                  try
                      Compiler.compile Compiler.Debug "test" harness (List.map Option.get changed) |> ignore
                      None
                  with CompileErrors faults ->
                      Some faults.Head.Rule
              yield e.Title, e.Kind.IsRejected, e.Code, rule ]

[<Theory; MemberData(nameof numbers)>]
let ``An example behaves as the specification says`` (index: int, name: string) =
    ignore name
    Support.register ()
    let example = examples[index]
    let sources = sourcesOf example.Source
    match example.Kind with
    | Accepted ->
        let image = Support.compileValid harness sources
        // A program with an entry point runs it, and must succeed.
        let code, _, errors = if example.Source.Contains "main = " then Support.run image else (Support.evaluate image; 0, "", "")
        Assert.True((code = 0), errors)
        let result = Compiler.check harness sources
        let checker = Check.Checker(result.Algebra, Check.Facts(), Faults())
        for m in Regex.Matches(example.Source, @"(?m)^//: (\w+) : (.*)$") do
            let written = result.Resolve(Parser.parseType (m.Groups[2].Value.TrimEnd()))
            let expected = checker.Type(written, result.Scope)
            let actual = result.Scope.Names[m.Groups[1].Value]
            Assert.True(result.Algebra.Same(actual, expected), $"{m.Groups[1].Value} : {result.Algebra.Show actual}")
    | Stops message ->
        let code, _, errors = Support.run (Support.compileValid harness sources)
        Assert.NotEqual(0, code)
        Assert.Contains(message, errors)
    | Rejected ->
        let error = Assert.Throws<CompileErrors>(fun () -> Compiler.compile Compiler.Debug "test" harness sources |> ignore)
        match error :> exn with
        | CompileErrors [ fault ] when fault.Rule = example.Code -> ()
        // One mistake is one error, also where other code depends on what is wrong.
        | CompileErrors faults ->
            let found = [ for fault in faults -> $"{fault.Rule} at {fault.Pos}: {fault.Message}" ]
            Assert.Fail(String.concat "\n" found)
        | _ -> failwith "Unexpected exception."

[<Fact>]
let ``Every rule in the specification has a valid and an invalid example`` () =
    let rules =
        [ for m in Regex.Matches(File.ReadAllText(Support.pathOf "SPEC.md"), @"(?m)^### ([3-7]\.\d+)\. ") -> m.Groups[1].Value ]
    let missing =
        [ for rule in rules do
              for accepted in [ true; false ] do
                  if not (examples |> Array.exists (fun e -> e.Rule = rule && (e.Kind = Accepted) = accepted)) then
                      yield rule, accepted ]
    Assert.Empty missing
    Assert.Empty(examples |> Array.filter (fun e -> not (List.contains e.Rule rules)))
