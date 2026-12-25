// SPDX-License-Identifier: GPL-3.0-or-later

/// What the compiler says about common mistakes, and where. That an error is found is the subject of tests/cases.txt; these
/// are the messages that a person reads often.
module I.Tests.DiagnosticTests

open Xunit
open I.Compiler

/// Code with '^' before the place of its only error.
let private calls : (string * string) list =
    [ "print(^1)", "'text' must be String, but it is 1."
      "print(^{ (1) })", "'text' must be String, but it is (1). Note that '( )' makes a set; group with '{ }'."
      "print^()", "The argument is (), but the function is (text : String) <- (#Console) -> (). 'text' has no argument."
      "arrays.map(^\"abc\", (x) { x })", "'items' must be Array[A], but it is \"abc\"."
      "arrays.map(arrays.of(1), ^(x : String) { x })",
      "'change' must be (1) <- (..N) -> String, but it is (x : String) -> String."
      "arrays.of(1, 2) |> arrays.filter(^(x) { x })", "'keep' must be (1 | 2) <- (..N) -> Bool, but it is (1 | 2) -> 1 | 2."
      "tasks.map(arrays.of(1), (x) { x }, limit = ^\"a\")", "'limit' must be Int, but it is \"a\"."
      "arrays.fold(^1, 2, (a, b) { a + b })", "'items' must be Array[A], but it is 1."
      "sql.all(schema.int, \"select ?\", ^print)", "Argument 3 must be Value, but it is (text : String) <- (#Console) -> ()."
      "arrays.each(arrays.of(1), ^(x) { x })", "'action' must be (1) <- (..N) -> (), but it is (1) -> 1."
      "(a : Bool) { ^@if(a && (a || a), 1, 2) }",
      "The patterns are not exhaustive. Missing: ((#True())). Note that '( )' makes a set; group with '{ }'." ]

let mistakes = TheoryData<string, string>()
for code, message in calls do
    mistakes.Add(code, message)

[<Theory; MemberData(nameof mistakes)>]
let ``A call names the argument that is wrong`` (code: string, message: string) =
    Support.register ()
    let start = "main = () {\n\t_ = "
    let source = start + code.Replace("^", "") + "\n\t()\n}\n"
    let errors = Compiler.onLargeStack (fun () -> (Compiler.Session([], [], false).Analyze [ Project.script "main.i" source ]).Errors)
    let error = Assert.Single errors
    Assert.Equal(message, Modules.display error.Message)
    let place = error.Pos.Value
    Assert.Equal((2, 6 + code.IndexOf '^'), (place.Line, place.Column))
