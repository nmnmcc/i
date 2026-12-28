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
        "xs |> (#Nil()) { total }"
        "& (_) {"
        "0"
        "}"
        "}"
        "g : (Int) -> Int ="
        "(0) { 1 } & (n) { n }" ],
      [ "area ="
        "\t  (#Circle(r)) { r }"
        "\t& (#Square(s)) { s }"
        ""
        "f = (xs) {"
        "\ttotal = xs"
        "\t\t|> sum"
        "\txs"
        "\t|> (#Nil()) { total }"
        "\t & (_) {"
        "\t\t0"
        "\t }"
        "}"
        ""
        "g : (Int) -> Int ="
        "\t(0) { 1 } & (n) { n }" ]
      "branches that follow one another on a line",
      [ "f = (o) { o |> (#Some(v)) {"
        "v } & (#None()) { 0 } }" ],
      [ "f = (o) {"
        "\to |> (#Some(v)) {"
        "\t\tv"
        "\t} & (#None()) { 0 }"
        "}" ]
      "a chain of branches among the items of a list",
      [ "a = fold(xs, (0) { 1 }"
        "& (n) { n })" ],
      [ "a = fold("
        "\txs,"
        "\t  (0) { 1 }"
        "\t& (n) { n },"
        ")" ]
      "brackets that share a line indent once",
      [ "f = (x) { x +"
        "x }"
        "g = () { h((a) {"
        "a }) }" ],
      [ "f = (x) {"
        "\tx +"
        "\t\tx"
        "}"
        ""
        "g = () {"
        "\th((a) {"
        "\t\ta"
        "\t})"
        "}" ]
      "a list is on one line or has one item on each line",
      [ "a = (1, 2,)"
        "b = (1,"
        "2, 3)"
        "c = f[Int,"
        "String](x = 1"
        ")"
        "d = (x ? x > 0"
        ") { x }"
        "e = ("
        ")" ],
      [ "a = (1, 2)"
        ""
        "b = ("
        "\t1,"
        "\t2,"
        "\t3,"
        ")"
        ""
        "c = f["
        "\tInt,"
        "\tString,"
        "]("
        "\tx = 1,"
        ")"
        ""
        "d = ("
        "\tx ? x > 0"
        ") { x }"
        ""
        "e = ()" ]
      "one statement on each line",
      [ "a = 1; b = 2;"
        "f = () { a; b }"
        "g = () { h(); -1 }" ],
      [ "a = 1"
        "b = 2"
        ""
        "f = () {"
        "\ta"
        "\tb"
        "}"
        ""
        "g = () {"
        "\th();"
        "\t-1"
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
        "}"
        "s = (host : String,"
        "port : Int) { host }" ],
      [ "r = () {"
        "\t("
        "\t\ta      = 1,  // one"
        "\t\tlonger = 20, // two"
        "\t\tf = (n) {"
        "\t\t\tn"
        "\t\t},"
        "\t\tb  = 3,"
        "\t\tcc = 4,"
        "\t)"
        "}"
        ""
        "s = ("
        "\thost : String,"
        "\tport : Int,"
        ") { host }" ]
      "imports and exports",
      [ "// A."
        "(strings = std/data/strings, (not, compare) = std/core, // order"
        "std/collections/arrays,"
        ""
        "  // Local."
        "  geometry/shapes)"
        "(main, #T(..), helper)"
        "main = () { print(show(4 / 2)) }" ],
      [ "// A."
        "("
        "\tstd/collections/arrays,"
        "\t(compare, not) = std/core, // order"
        "\tstrings = std/data/strings,"
        ""
        "\t// Local."
        "\tgeometry/shapes,"
        ")"
        ""
        "("
        "\tmain,"
        "\t#T(..),"
        "\thelper,"
        ")"
        ""
        "main = () { print(show(4 / 2)) }" ]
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
      "foreign regions are kept",
      [ "a=1"
        "--- csharp   "
        "  public static long F()  =>   1;"
        ""
        ""
        "--- i"
        "b=2" ],
      [ "a = 1"
        "--- csharp"
        "  public static long F()  =>   1;"
        ""
        ""
        "--- i"
        "b = 2" ]
      "a ',' that an import gains or loses moves nothing after it",
      [ "((#None,"
        "#Some) = std/options, (print,) = std/system/console)"
        "f = () {"
        "  a = #Some(1)"
        "  print(show((a, #None())))"
        "}" ],
      [ "("
        "\t("
        "\t\t#None,"
        "\t\t#Some,"
        "\t) = std/options,"
        "\t(print) = std/system/console,"
        ")"
        ""
        "f = () {"
        "\ta = #Some(1)"
        "\tprint(show((a, #None())))"
        "}" ] ]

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
        [| for directory in [ "pkgs"; "tools"; "examples"; "tests/run" ] do
               let found = Directory.GetFiles(Support.pathOf directory, "*.i", SearchOption.AllDirectories)
               for path in Array.sort found do
                   yield Path.GetRelativePath(Support.pathOf ".", path) |])

[<Theory; MemberData(nameof files)>]
let ``A source file of the repository is formatted`` (file: string) =
    let text = File.ReadAllText(Support.pathOf file)
    Assert.Equal(text, format text)

/// Spaces, tabs, and indentation of the author do not change the layout.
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
        [ for source in List.concat (ExampleTests.programs ()) do
            try
                let once = format source.Text
                Assert.Equal(once, format once)
                yield once
            // Some examples are rejected because they do not parse.
            with :? CompileError -> () ]
    Assert.NotEmpty formatted

/// Formatting moves tokens between lines, so what a program means must not depend on that.
[<Fact>]
let ``A formatted example of the specification is accepted or rejected as before`` () =
    let formatted (source: Project.Source) =
        // Some examples are rejected because they do not parse.
        try Some { source with Text = format source.Text }
        with :? CompileError -> None
    let changed =
        [ for title, rejected, code, rule in ExampleTests.outcomes formatted do
              let expected = if rejected then Some code else None
              if rule <> expected then yield title, rule ]
    Assert.Empty changed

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
