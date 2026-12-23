// SPDX-License-Identifier: GPL-3.0-or-later

/// 'i fmt' writes each program in one layout.
module I.Tests.FormatTests

open System
open System.Diagnostics
open System.IO
open Xunit
open I.Compiler

let private format (text: string) = Compiler.onLargeStack (fun () -> Formatter.format 0 "a.i" text)

/// Text from its lines.
let private lines (text: string list) = String.concat "" [ for line in text -> line + "\n" ]

let layouts =
    [ "spaces between tokens",
      [ "f=(x:Int,y:Int){x+y * -x - -1}"
        "g = [ A ] ( ..items : A ) -> Array [ A ] { items }"
        "h = (p){ p . 0 . 1 + q ( - p ) }"
        "#W=[O,I,A](O,(I)->Step[O,I,A])" ],
      [ "f = (x : Int, y : Int) { x + y * -x - -1 }"
        "g = [A](..items : A) -> Array[A] { items }"
        "h = (p) { p.0.1 + q(-p) }"
        "#W = [O, I, A](O, (I) -> Step[O, I, A])" ]
      "tabs for indentation",
      [ "f = (x) {"
        "    g((y) {"
        "  y"
        "        })"
        "  z = x ||"
        "  x"
        "a = x"
        "- x"
        "a"
        "  }" ],
      [ "f = (x) {"
        "\tg((y) {"
        "\t\ty"
        "\t})"
        "\tz = x ||"
        "\t\tx"
        "\ta = x"
        "\t\t- x"
        "\ta"
        "}" ]
      "branches and pipelines",
      [ "area = (#Circle(r)) { r }"
        "  & (#Square(s)) { s }"
        "f = (xs) {"
        "total = xs"
        "|> sum"
        "xs"
        "|> (#Nil()) { total }"
        "& (_) {"
        "0"
        "}"
        "}"
        "g : (Int) -> Int ="
        "(0) { 1 } & (n) { n }" ],
      [ "area = (#Circle(r)) { r }"
        "& (#Square(s)) { s }"
        "f = (xs) {"
        "\ttotal = xs"
        "\t\t|> sum"
        "\txs"
        "\t|> (#Nil()) { total }"
        "\t& (_) {"
        "\t\t0"
        "\t}"
        "}"
        "g : (Int) -> Int ="
        "\t(0) { 1 } & (n) { n }" ]
      "brackets that share a line indent once",
      [ "f = (x) { x +"
        "x }"
        "g = () { h(k(1,"
        "2),"
        "3)"
        "}" ],
      [ "f = (x) { x +"
        "\tx }"
        "g = () { h(k(1,"
        "\t2),"
        "\t3)"
        "}" ]
      "aligned labels and comments",
      [ "r = () {"
        "("
        "a=1,   // one"
        "longer = 20, // two"
        "f = (n) {"
        "n"
        "},"
        "b = 3,"
        "cc = 4"
        ")"
        "}" ],
      [ "r = () {"
        "\t("
        "\t\ta      = 1,  // one"
        "\t\tlonger = 20, // two"
        "\t\tf = (n) {"
        "\t\t\tn"
        "\t\t},"
        "\t\tb  = 3,"
        "\t\tcc = 4"
        "\t)"
        "}" ]
      "blank lines and comments on their own lines",
      [ ""
        ""
        "  // A."
        "a = 1"
        ""
        ""
        ""
        "f = () {"
        ""
        "a   "
        "// B."
        "   "
        "}"
        ""
        "" ],
      [ "// A."
        "a = 1"
        ""
        "f = () {"
        "\ta"
        "\t// B."
        "}" ]
      "module paths",
      [ "( arrays = std / arrays , ( show ) = std/core )"
        "(main)"
        "main = () { print(show(4 / 2)) }" ],
      [ "(arrays = std/arrays, (show) = std/core)"
        "(main)"
        "main = () { print(show(4 / 2)) }" ]
      "foreign regions are kept",
      [ "a=1"
        "--- C#   "
        "  public static long F()  =>   1;"
        ""
        ""
        "--- i"
        "b=2" ],
      [ "a = 1"
        "--- C#"
        "  public static long F()  =>   1;"
        ""
        ""
        "--- i"
        "b = 2" ] ]

let layoutNames = TheoryData<string>([| for name, _, _ in layouts -> name |])

[<Theory; MemberData(nameof layoutNames)>]
let ``A source has one layout`` (name: string) =
    let _, source, expected = layouts |> List.find (fun (n, _, _) -> n = name)
    let actual = format (lines source)
    Assert.Equal(lines expected, actual)
    Assert.Equal(actual, format actual)

[<Fact>]
let ``Line endings and a byte order mark are normalized`` () =
    Assert.Equal("a = 1\nb = 2\n", format "\uFEFFa = 1\r\nb = 2")

/// The source files of the repository, which are all formatted.
let files =
    TheoryData<string>(
        [| for directory in [ "std"; "examples"; "tests/run" ] do
               let found = Directory.GetFiles(Support.pathOf directory, "*.i", SearchOption.AllDirectories)
               for path in Array.sort found do
                   yield Path.GetRelativePath(Support.pathOf ".", path) |])

[<Theory; MemberData(nameof files)>]
let ``A source file of the repository is formatted`` (file: string) =
    let text = File.ReadAllText(Support.pathOf file)
    Assert.Equal(text, format text)

/// The layout depends on the line breaks of the author and on no other white space.
[<Theory; MemberData(nameof files)>]
let ``The layout does not depend on the spaces of the author`` (file: string) =
    let text = File.ReadAllText(Support.pathOf file)
    let code = (fst (Regions.split file text)).Split '\n'
    let changed =
        Array.map2
            (fun (line: string) (code: string) ->
                // Regions and dividers are blank in the i text.
                if code.Trim() = "" then line
                elif line.Contains '"' || line.Contains "//" then "   " + line.Trim() + "  "
                else "  " + line.Trim().Replace(" ", "   ") + " \t")
            (text.Split '\n')
            code
    Assert.Equal(text, format (String.Join("\n", changed)))

[<Fact>]
let ``Every example of the specification can be formatted`` () =
    let formatted =
        [ for source in ExampleTests.allSources () do
            try
                let once = format source.Text
                Assert.Equal(once, format once)
                yield once
            // Some examples are rejected because they do not parse.
            with :? CompileError -> () ]
    Assert.NotEmpty formatted

[<Fact>]
let ``The command formats files and checks them`` () =
    let directory = Directory.CreateTempSubdirectory "i-fmt-"
    try
        let path = Path.Combine(directory.FullName, "a.i")
        let run (arguments: string list) =
            let start =
                ProcessStartInfo(
                    "dotnet", [ Path.Combine(AppContext.BaseDirectory, "i.dll"); "fmt"; yield! arguments ],
                    RedirectStandardOutput = true, RedirectStandardError = true)
            let result = Process.RunAndCaptureText start
            result.ExitStatus.ExitCode, result.StandardOutput.Trim()

        File.WriteAllText(path, "a=1\n")
        Assert.Equal((1, path), run [ "--check"; directory.FullName ])
        Assert.Equal("a=1\n", File.ReadAllText path)
        Assert.Equal((0, path), run [ directory.FullName ])
        Assert.Equal("a = 1\n", File.ReadAllText path)
        Assert.Equal((0, ""), run [ "--check"; directory.FullName ])

        File.WriteAllText(path, "a = (\n")
        Assert.Equal(2, fst (run [ path ]))
        Assert.Equal("a = (\n", File.ReadAllText path)
    finally
        directory.Delete(recursive = true)
