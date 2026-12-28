// SPDX-License-Identifier: GPL-3.0-or-later

/// What the compiler says about common mistakes, and where. That an error is found is the subject of tests/cases.txt; these
/// are the messages that a person reads often.
module I.Tests.DiagnosticTests

open Xunit
open I.Compiler

/// Code with '^' before the place of its only error.
let private calls : (string * string) list =
    [ "print(^1)", "'text' must be String, but it is 1."
      // The service of the users of the module comes first, not that of its drivers.
      "sql^.script(\"create table t (n integer)\")",
      "The module 'sql' does not export 'script'. It is a function of '#Sql' and of '#Connection': a function that uses it names the service, as in '<- (sql : #Sql)'."
      "print(^{ (1) })", "'text' must be String, but it is (1). Note that '( )' makes a set; group with '{ }'."
      "print^()", "The argument is (), but the function is (text : String) <- (#Console) -> (). 'text' has no argument."
      "time.#Duration^(1)",
      "The argument is (1), but the function is (milliseconds = Int) -> #Duration. The parameter 'milliseconds' has a label, so write 'milliseconds = ...'."
      "time.seconds(1) |> (^time.#Duration(n)) { n }",
      "The member 'milliseconds' of '#Duration' has a label, so write 'milliseconds' or 'milliseconds = ...'."
      "time.seconds(1) |> (time.#Duration(millis = ^n)) { n }",
      "'#Duration' has no member 'millis'. It has 'milliseconds'."
      "time.seconds(1) |> (^time.#Duration()) { 1 }",
      "The pattern leaves out 'milliseconds' of '#Duration'. Write '..' for what it does not look at."
      // The property adds 'String' to what its function can raise, which has it already.
      "http.fixed(^(_) { testing.property(schemas.int, (_) { raise(\"\" <> \"\") }); http.text(\"\") }, () { () })",
      "'handler' needs #Fail[String], but it is called with #Fail[#Response]. Handle the other failures in the function, such as with 'catch'."
      "print^(\"a\", \"b\")",
      "The argument is (\"a\", \"b\"), but the function is (text : String) <- (#Console) -> (). There are more arguments than parameters."
      "arrays.map(^\"abc\", (x) { x })", "'items' must be Array[A], but it is \"abc\"."
      "arrays.map(arrays.of(1), ^(x : String) { x })",
      "'change' must be (1) <- (..N) -> String, but it is (x : String) -> String."
      "arrays.of(1, 2) |> arrays.filter(^(x) { x })", "'keep' must be (1 | 2) <- (..N) -> Bool, but it is (1 | 2) -> 1 | 2."
      "tasks.map(arrays.of(1), (x) { x }, concurrency = ^\"a\")", "'concurrency' must be Int, but it is \"a\"."
      "arrays.fold(^1, 2, (a, b) { a + b })", "'items' must be Array[A], but it is 1."
      "queues.unbounded().offer(^\"a\")",
      "Argument 1 must be Never, but it is \"a\". No value is a Never: a type argument that nothing determines becomes one, so write it, as in 'queues.unbounded[String]()'."
      "sql.all(schemas.int, \"select ?\", ^print)", "Argument 3 must be Value, but it is (text : String) <- (#Console) -> ()."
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

/// Programs with one error.
let private programs : (string * string) list =
    [ "(\n\tstd/data/decimals,\n)\n\nmain = () {\n\t_ = decimals.#Decimal(1, 1, \"1\")\n\t()\n}\n",
      "The module 'decimals' exports the type '#Decimal' and not its constructor."
      "#Duration = (seconds = Int)\n\nwait = (length : #Duration) { length.seconds }\n\nmain = () {\n\t_ = wait(time.seconds(1))\n\t()\n}\n",
      "'length' must be #Duration, but it is time.#Duration."
      // The union has a name, but one of its cases has no .NET type.
      "#Leaf = ()\n#Node = [A](value = A & Data)\nTree = [A] #Leaf | #Node[A]\nkeep = [A](t : Tree[A]) -> Tree[A] { t }\n--- csharp pure\npublic static long One() { I.Keep<long>(new Leaf()); return 1; }\n--- i\nmain = () { print(show(one())) }\n",
      "A region cannot use 'keep', because its type has Tree[A], which has no .NET type: one of its cases, #Node[A & Data], has no .NET type: the type of 'value', A & Data, has no .NET type."
      // The pattern is of a type that has no values, which the message says why.
      "#End = ()\n#Cell = (value = Int, next = #Cell)\nfirst = (list : #Cell | #End) { list |> (#Cell(value = v, next = _)) { v } & (#End()) { 0 } }\nmain = () { print(show(first(#End()))) }\n",
      "This branch is unreachable. '#Cell' has no values: its 'next' is #Cell, which has none."
      // A macro that needs a function with a constructor of an unknown module in a pattern does not run.
      "made = () -> String {\n\tfound = #Some(1)\n\tfound |> (unknown.#Some(n)) { show(n) } & (_) { \"\" }\n}\n\nmain = () { print(@made()) }\n",
      "'unknown' is not an imported module."
      // A macro of the library says what its caller has written wrong, and nothing else follows from it.
      "main = () {\n\t_ = @schemas.of((a = schemas.int, schemas.string))\n\t()\n}\n",
      "'@schemas.of' takes a type, as in '@schemas.of[#User]()', a set such as '(name = schemas.string)', or constructors such as '#User(name = schemas.string)'."
      "#User = (name = String)\n\nmain = () {\n\t_ = @schemas.of[#User](age = schemas.int)\n\t()\n}\n",
      "@schemas.of: '#User' has no key 'age'."
      "main = () {\n\t_ = @orm.table(\"person\", schemas.int)\n\t()\n}\n",
      "@orm.table: the columns are a set with labels, such as '(title = schemas.string)'."
      "main = () {\n\t_ = @orm.table(\"person\", (id = schemas.int), key = \"id\")\n\t()\n}\n",
      "@orm.table: 'key' is the name of a further column, so it cannot be 'id'." ]

let wrong = TheoryData<string, string>()
for source, message in programs do
    wrong.Add(source, message)

[<Theory; MemberData(nameof wrong)>]
let ``An error says what is wrong`` (source: string, message: string) =
    Support.register ()
    let errors = Compiler.onLargeStack (fun () -> (Compiler.Session([], [], false).Analyze [ Project.script "main.i" source ]).Errors)
    Assert.Equal(message, Modules.display (Assert.Single errors).Message)
