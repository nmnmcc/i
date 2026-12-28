// SPDX-License-Identifier: GPL-3.0-or-later

/// What an editor asks about a program, by examples.
module I.Tests.EditorTests

open System
open System.IO
open Xunit
open I.Compiler
open I.Cli.Workspace
open I.Cli.Editor
open I.Cli.Completion

/// Asks about files of a project in a directory of its own. '¦' marks the cursor in the text of one of them.
let private inProject (files: (string * string) list) (ask: Workspace -> string -> Place -> unit) =
    Support.register ()
    let directory = Directory.CreateTempSubdirectory "i-editor-"
    try
        let write (name: string) (text: string) =
            let path = Path.GetFullPath(Path.Combine(directory.FullName, name))
            Directory.CreateDirectory(string (Path.GetDirectoryName path)) |> ignore
            File.WriteAllText(path, text)
            path
        let written = [ for name, text in files -> write name (text.Replace("¦", "")), text ]
        let path, text = written |> List.find (fun (_, text) -> text.Contains '¦')
        let before = text.Substring(0, text.IndexOf '¦').Split '\n'
        let workspace = Workspace(Folders = [ directory.FullName ])
        let at = { Line = before.Length; Column = before[before.Length - 1].Length + 1 }
        Compiler.onLargeStack (fun () -> ask workspace path at)
    finally directory.Delete(recursive = true)

/// Asks about a program that is one file.
let private inFile (text: string) (ask: View -> Place -> 'a) : 'a =
    let mutable answer = None
    inProject [ "a.i", text ] (fun workspace path at -> answer <- Some(ask (workspace.View path).Value at))
    answer.Value

let private equal (expected: string) (actual: string) = Assert.Equal(expected.ReplaceLineEndings "\n", actual)

/// The text of a file after changes in it.
let private changed (workspace: Workspace) (path: string) (edits: Edit list) : string =
    apply (workspace.Text path) (edits |> List.filter (fun e -> e.Range.Path = path))

let private shapes =
    """// SPDX-License-Identifier: MIT

// Shapes and their areas.

(
	#Circle(..),
	Shape,
	area,
	quarter,
)

// A round shape.
#Circle = (
	// The distance from the center.
	radius = Float,
	name = String,
)

#Square = (side = Float)

Shape = #Circle | #Square

// The area of a shape. It
// is never negative.
area = (shape : Shape) -> Float {
	shape
	|> (#Circle(radius, ..)) { 3.0 * radius * radius }
	&  (#Square(side = a)) { a * a }
}

--- csharp
public static double Quarter(double all) => Part(all, 4);
static double Part(double all, double count) => all / count;
--- i

fallback = area(#Square(side = 1.0))
"""

let private project (main: string) =
    [ "i.toml", "name = \"shop\"\n"
      "src/shapes.i", shapes
      "src/main.i", main ]

let private explained (main: string) : string =
    let mutable shown = ""
    inProject (project main) (fun workspace path at ->
        match hover (workspace.View path).Value at with
        | Some found -> shown <- $"{found.Language}: {found.Code}\n{found.Text}"
        | None -> ())
    shown

[<Fact>]
let ``An explanation has the type, the definition, and the comment`` () =
    let main (body: string) = "(\n\t(#Circle, area, quarter) = shop/shapes,\n)\n\nmain = () {\n\t" + body + "\n}\n"
    equal "i: area : (shape : Shape) -> Float\nThe area of a shape. It\nis never negative." (explained (main "print(show(ar¦ea(#Circle(radius = 1.0, name = \"a\"))))"))
    equal
        "i: #Circle = (\n\t// The distance from the center.\n\tradius = Float,\n\tname = String,\n)\nA round shape."
        (explained (main "print(show(area(#Cir¦cle(radius = 1.0, name = \"a\"))))"))
    equal "i: radius : Float\nThe distance from the center." (explained (main "print(show(area(#Circle(rad¦ius = 1.0, name = \"a\"))))"))
    equal "i: radius : Float\nThe distance from the center." (explained (main "c = #Circle(radius = 1.0, name = \"a\")\n\tprint(show(c.radi¦us))"))
    equal "i: c : #Circle\n" (explained (main "c¦ = #Circle(radius = 1.0, name = \"a\")\n\tprint(show(c.radius))"))
    // What a module is for stands at its start.
    equal "i: shop/shapes\nShapes and their areas." (explained ("(\n\tshop/sha¦pes,\n)\n\nmain = () { print(show(shapes.quarter(1.0))) }\n"))
    equal "i: Int\nWhole numbers of 64 bits." (explained "main = () { print(show(((n : In¦t) { n })(1))) }\n")
    // A label that the function does not write is explained by the function. It is not the name of a position.
    let log = "// Keeps the fields.\nlog = (text : String, .. = fields : Int) { (text, fields) }\n\n"
    equal "i: user : Int\nKeeps the fields." (explained (log + "main = () { print(show(log(\"a\", us¦er = 3))) }\n"))
    equal "i: text : Int\nKeeps the fields." (explained (log + "main = () { print(show(log(\"a\", te¦xt = 3))) }\n"))

[<Fact>]
let ``The comment of a union explains a case that has none`` () =
    let explains (code: string) =
        inFile
            ("// A way to move.\nDirection = #Up | #Down\n\n#Up = ()\n// Away from the top.\n#Down = ()\n\n" + code)
            (fun view at -> (hover view at).Value.Text)
    Assert.Equal("A way to move.", explains "main = () { print(show(#U¦p())) }\n")
    Assert.Equal("Away from the top.", explains "main = () { print(show(#Do¦wn())) }\n")

[<Fact>]
let ``A definition can be in another module, in a region, and in the library`` () =
    let target (main: string) =
        let mutable found = "", { Line = 0; Column = 0 }
        inProject (project main) (fun workspace path at ->
            let place = (definition (workspace.View path).Value at).Value
            found <- Path.GetFileName place.Path |> string, place.From)
        found
    let line (text: string) =
        let before = shapes.Substring(0, shapes.IndexOf(text, StringComparison.Ordinal))
        (before.Split '\n').Length
    let main (body: string) = "(\n\tshop/shapes,\n)\n\nmain = () { " + body + " }\n"
    Assert.Equal(("shapes.i", { Line = line "area = "; Column = 1 }), target (main "print(show(shapes.ar¦ea(shapes.#Circle(radius = 1.0, name = \"\"))))"))
    Assert.Equal(("shapes.i", { Line = line "public static"; Column = 22 }), target (main "print(show(shapes.quart¦er(1.0)))"))
    Assert.Equal(("shapes.i", { Line = line "\tradius = "; Column = 2 }), target (main "print(show(shapes.#Circle(radius = 1.0, name = \"\").radius¦))"))
    Assert.Equal(("shapes.i", { Line = 1; Column = 1 }), target (main "print(show(sha¦pes.quarter(1.0)))"))
    Assert.Equal(("main.i", { Line = 6; Column = 2 }), target (main "\n\tn = 1\n\tprint(show(n¦))\n"))
    Assert.Equal("arrays.i", fst (target (main "print(show(arrays.ma¦p(arrays.of(1), (n) { n })))")))
    let log = "log = (text : String, .. = fields : Int) { (text, fields) }\n\n"
    Assert.Equal(("main.i", { Line = 1; Column = 1 }), target (log + "main = () { print(show(log(\"a\", te¦xt = 3))) }\n"))

/// The files after the name at the cursor has got another one, or the reason why it has not.
let private afterRename (files: (string * string) list) (name: string) : string list =
    let mutable result = []
    inProject files (fun workspace path at ->
        result <-
            try
                let edits = rename workspace path at name
                let root = workspace.Folders.Head
                [ for file, text in files do
                      let after = changed workspace (Path.GetFullPath(Path.Combine(root, file))) edits
                      if after <> text.Replace("¦", "") then yield after ]
            with Refused message -> [ message ])
    result

[<Fact>]
let ``A region that names a case through its union is renamed with the case`` () =
    let shapes = "(\n\t#Circle(..),\n\t#Square(..),\n\tShape,\n)\n\n#Cir¦cle = (radius = Float)\n#Square = (side = Float)\nShape = #Circle | #Square\n"
    let main =
        "(\n\t(csharp) = std/languages,\n\t(Shape) = app/shapes,\n)\n\n--- csharp pure\npublic static Shape Unit() => new Circle(1.0);\n"
        + "--- i\nmain = () { print(show(unit())) }\n"
    let after = afterRename [ "i.toml", "name = \"app\"\n"; "src/shapes.i", shapes; "src/main.i", main ] "#Disc"
    equal (shapes.Replace("#Cir¦cle", "#Disc").Replace("| #Circle", "| #Disc").Replace("#Circle", "#Disc")) after[0]
    equal (main.Replace("new Circle", "new Disc")) after[1]

[<Fact>]
let ``The name of a page is defined and renamed on the divider of its region`` () =
    let pages = "(\n\thello,\n)\n\n--- html hello\n<h1>Hello</h1>\n"
    let project =
        [ "i.toml", "name = \"shop\"\n"
          "src/pages.i", pages
          "src/main.i", "(\n\tshop/pages,\n)\n\nmain = () { print(pages.hel¦lo) }\n" ]
    let mutable found = "", { Line = 0; Column = 0 }
    inProject project (fun workspace path at ->
        let place = (definition (workspace.View path).Value at).Value
        found <- Path.GetFileName place.Path |> string, place.From)
    Assert.Equal(("pages.i", { Line = 5; Column = 10 }), found)
    Assert.Equal<string list>(
        [ "(\n\tgreeting,\n)\n\n--- html greeting\n<h1>Hello</h1>\n"
          "(\n\tshop/pages,\n)\n\nmain = () { print(pages.greeting) }\n" ],
        afterRename project "greeting"
    )

[<Fact>]
let ``A new name replaces the old one everywhere`` () =
    let files (main: string) (parts: string) =
        [ "i.toml", "name = \"shop\"\n"; "src/main.i", main; "src/parts.i", parts ]
    let main = "(\n\t(#Pair, sum) = shop/parts,\n)\n\nmain = () {\n\tprint(show(sum(#Pair(left = 1, right = 2), scale = 3)))\n}\n"
    let parts =
        "(\n\t#Pair(..),\n\tsum,\n)\n\n#Pair = (left = Int, right = Int)\n\n"
        + "sum = (pair : #Pair, scale : Int) -> Int { pair |> (#Pair(left, right)) { times(left + right, scale) } }\n\n"
        + "--- csharp\npublic static long Times(long a, long b) => a * b;\n"
    let after (edited: string) (old: string) (name: string) =
        afterRename (files (main.Replace(edited, edited.Replace(old, old + "¦"))) parts) name
    // A function, with its import and its export.
    Assert.Equal<string list>([ main.Replace("sum", "total"); parts.Replace("sum", "total") ], after "(sum(" "sum" "total")
    // A parameter, whose name the calls use.
    Assert.Equal<string list>([ main.Replace("scale", "factor"); parts.Replace("scale", "factor") ], after "scale = 3" "scale" "factor")
    // The label of a type. A name in a pattern that takes the label keeps its own name.
    Assert.Equal<string list>(
        [ main.Replace("left", "first")
          parts.Replace("(left = Int", "(first = Int").Replace("#Pair(left, right)", "#Pair(first = left, right)") ],
        after "left = 1" "left" "first")
    // A type.
    Assert.Equal<string list>([ main.Replace("#Pair", "#Couple"); parts.Replace("#Pair", "#Couple") ], after "sum(#Pair" "#Pair" "Couple")
    let inside (edited: string) (old: string) (name: string) =
        afterRename (files main (parts.Replace(edited, edited.Replace(old, old + "¦")))) name
    // The name in a pattern keeps the label.
    Assert.Equal<string list>(
        [ parts.Replace("#Pair(left, right)", "#Pair(left = l, right)").Replace("left + right", "l + right") ],
        inside "times(left" "left" "l")
    // A function of a region, by its i name and by its C# name.
    let times = [ parts.Replace("times", "multiply_both").Replace("Times", "MultiplyBoth") ]
    Assert.Equal<string list>(times, inside "{ times(" "times" "multiply_both")
    Assert.Equal<string list>(times, inside "long Times" "Times" "MultiplyBoth")
    // What a region has for itself.
    Assert.Equal<string list>([ parts.Replace("long a, long b) => a * b", "long x, long b) => x * b") ], inside "a * b" "a" "x")
    // A type of a region can have the name of one of i, which is another one.
    let own = parts + "private sealed class Pair { public static long One = 1; }\npublic static long Two() => Pair.One * 2;\n"
    Assert.Equal<string list>(
        [ main.Replace("#Pair", "#Couple"); own.Replace("#Pair", "#Couple") ],
        afterRename (files (main.Replace("sum(#Pair", "sum(#Pair¦")) own) "Couple")

[<Fact>]
let ``A new name of a type replaces the name of its class in regions`` () =
    // Neither a text nor a comment changes, and 'System.Clock' would be another type.
    let source =
        "#Clock = (now = () -> Int)\n\n--- csharp\n// A Clock.\n"
        + "public static long Now([Need] Clock clock) => clock.Now();\npublic static string Name() => \"Clock\";\n"
        + "--- fsharp\nlet later (clock: Clock) = clock.Now.Invoke() + 1L // Clock\n--- i\n"
        + "main = () <- (clock : #Clock) { print(show((now(), later(clock), name()))) }\n"
    let expected =
        source.Replace("#Clock", "#Watch").Replace("[Need] Clock", "[Need] Watch").Replace("(clock: Clock)", "(clock: Watch)")
    let after (place: string) (marked: string) (name: string) =
        List.exactlyOne (afterRename [ "a.i", source.Replace(place, marked) ] name)
    equal expected (after "#Clock =" "#Clo¦ck =" "#Watch")
    equal expected (after "[Need] Clock" "[Need] Clo¦ck" "Watch")

[<Fact>]
let ``A new name of a label replaces the name of its field in regions`` () =
    let source =
        "#Pair = (left_part = Int, right = Int)\n\n--- csharp pure\npublic static long Left(Pair pair) => pair.LeftPart;\n"
        + "public static bool Positive(Pair pair) => pair is { LeftPart: > 0 } && (pair with { LeftPart = 0 }).Right > 0;\n"
        + "--- fsharp pure\nlet both (pair: Pair) = pair.LeftPart + pair.Right\n"
        + "--- i\nmain = () {\n\tpair = #Pair(left_part = 1, right = 2)\n\tprint(show((left(pair), positive(pair), both(pair))))\n}\n"
    let renamed (marked: string) (name: string) =
        List.exactlyOne (afterRename [ "a.i", source.Replace(marked.Replace("¦", ""), marked) ] name)
    let expected = source.Replace("left_part", "first_part").Replace("LeftPart", "FirstPart")
    equal expected (renamed "left¦_part = Int" "first_part")
    equal expected (renamed "=> pair.Left¦Part" "FirstPart")

[<Fact>]
let ``A region leads to the unions of i and to their cases`` () =
    let source =
        "#Circle = (radius = Float)\n#Square = (side = Float)\n\n// A shape.\nShape = #Circle | #Square\n\n--- csharp pure\n"
        + "public static double Area(Shape shape) => shape switch { Circle(var r) => 3 * r * r, Square s => s.Side };\n"
        + "public static Option<Shape> First() => new Some<Shape>(new Square(1));\n"
        + "--- fsharp pure\nlet same (shape: Shape) = shape\n--- i\n"
        + "main = () { print(show((area(#Circle(radius = 1.0)), first(), same(#Square(side = 1.0))))) }\n"
    let marked (place: string) = source.Replace(place.Replace("¦", ""), place)
    let target place =
        inFile (marked place) (fun view at ->
            match definition view at with
            | Some found -> Path.GetFileName found.Path, found.From.Line
            | None -> $"Nothing is known of '{place}'.", 0)
    Assert.Equal(("a.i", 5), target "Area(Sha¦pe")
    Assert.Equal(("a.i", 5), target "(shape: Sha¦pe)")
    Assert.Equal(("a.i", 1), target "Cir¦cle(var r)")
    Assert.Equal("options.i", fst (target "static Opt¦ion<"))
    Assert.Equal("options.i", fst (target "new So¦me<"))
    let after (place: string) (name: string) = List.exactlyOne (afterRename [ "a.i", marked place ] name)
    let expected = source.Replace("Shape =", "Form =").Replace("Shape shape", "Form shape").Replace("<Shape>", "<Form>").Replace(": Shape", ": Form")
    equal expected (after "Sha¦pe =" "Form")
    equal expected (after "Some<Sha¦pe>" "Form")
    equal (source.Replace("Circle", "Ring")) (after "#Cir¦cle =" "Ring")
    // A name that a region opens is not one of i.
    let source =
        "#Match = (index = Int)\n\n--- csharp pure\nusing System.Text.RegularExpressions;\n"
        + "public static global::Match Find(string text) { Match found = Regex.Match(text, \"b\"); return new(found.Index); }\n"
        + "--- fsharp pure\nopen System.Text.RegularExpressions\nlet place (text: string) = (Regex.Match(text, \"b\") : Match).Index |> int64\n--- i\n"
        + "main = () { print(show((find(\"ab\"), place(\"ab\")))) }\n"
    equal
        (source.Replace("#Match", "#Place").Replace("global::Match", "global::Place"))
        (List.exactlyOne (afterRename [ "a.i", source.Replace("#Match", "#Mat¦ch") ] "#Place"))

[<Fact>]
let ``A region leads to the names of i, whatever its language`` () =
    let language =
        "// Constants, one in each line.\nconstants = (_ : String, text : String) <- (compiler : #Compiler) -> #Syntax {\n"
        + "\tcompiler.parse(text, 1, 1)\n}\n\n"
        + "// A state.\n#Closed = ()\n\nfirst_state = () { #Closed() }\n\n"
    let source = language + "--- constants\nlast_state = first_state\nstart = #Closed()\n--- i\nmain = () { print(show((last_state(), start))) }\n"
    let marked (place: string) = source.Replace(place.Replace("¦", ""), place)
    let target place =
        inFile (marked place) (fun view at ->
            match definition view at with
            | Some found -> found.From.Line
            | None -> 0)
    Assert.Equal(2, target "--- const¦ants")
    Assert.Equal(9, target "= first¦_state\n")
    Assert.Equal(7, target "start = #Clo¦sed()")
    inFile (marked "--- const¦ants") (fun view at -> Assert.Contains("Constants, one in each line.", (hover view at).Value.Text))
    inFile (marked "start = #Clo¦sed()") (fun view at -> Assert.Contains("A state.", (hover view at).Value.Text))
    let after (place: string) (name: string) = List.exactlyOne (afterRename [ "a.i", marked place ] name)
    equal (source.Replace("first_state", "the_first")) (after "= first¦_state\n" "the_first")
    equal (source.Replace("first_state", "the_first")) (after "first¦_state = ()" "the_first")
    equal (source.Replace("#Closed", "#Shut")) (after "start = #Clo¦sed()" "#Shut")
    equal (source.Replace("last_state", "final_state")) (after "show((last¦_state" "final_state")
    equal (source.Replace("constants", "definitions_of")) (after "--- const¦ants" "definitions_of")

/// A template language and a language of names, written in i, with a region of each.
let private templates =
    "letter = (header : String, text : String) <- (compiler : #Compiler) -> #Syntax {\n"
    + "\tparts = strings.split(text, \"|\")\n"
    + "\tbefore = syntax.text(arrays.at(parts, 0))\n"
    + "\tvalue = syntax.expression(arrays.at(parts, 1), 1, strings.length(arrays.at(parts, 0)) + 2)\n"
    + "\tfunction = syntax.expression(header <> \" -> String { body }\", 0, 1)\n"
    + "\tsyntax.definitions(arrays.of((syntax.var(\"letter_to\"), syntax.replace(function, \"body\", `{ ~before <> ~value }))))\n}\n\n"
    + "// Doubles a text.\ntwice = (text : String, times : Int) -> String { strings.repeat(text, times * 2) }\n\n"
    + "--- letter (person : String, count : Int)\nDon't \"worry, |twice(person, count)|\n"
    + "--- i\nmain = () { print(letter_to(\"Ada\", 1)) }\n"

[<Fact>]
let ``The i code in a region of any language has the help of the editor`` () =
    let marked (place: string) =
        let found = templates.Replace(place.Replace("¦", ""), place)
        Assert.NotEqual<string>(templates, found)
        found
    let suggested (text: string) =
        inFile text (fun view at ->
            let _, found, _ = complete view at
            [ for s in found -> s.Name ])
    // The parameters are those on the divider.
    let names = suggested (templates.Replace("|twice(person, count)|", "|twice(per¦, count)|"))
    Assert.Contains("person", names)
    Assert.Contains("count", names)
    Assert.Contains("twice", names)
    Assert.DoesNotContain("parts", names)
    Assert.Contains("to_upper", suggested (templates.Replace("|twice(person, count)|", "|strings.¦|")))
    Assert.Contains("String", suggested (templates.Replace("(person : String,", "(person : Str¦,")))
    // The rest of the text is no i code.
    Assert.Empty(suggested (templates.Replace("Don't", "Don¦'t")))
    inFile (marked "twice(person, ¦count)|") (fun view at ->
        let shapes, active = (signature view at).Value
        Assert.Equal("twice(text : String, times : Int) -> String", shapes[active].Text)
        Assert.Equal(Some 1, shapes[active].Active))
    let code (place: string) = inFile (marked place) (fun view at -> (hover view at).Value.Code)
    Assert.Equal("person : String", code "|twice(per¦son")
    Assert.Equal("count : Int", code "String, cou¦nt : Int)\nDon't")
    Assert.Equal("letter_to : (person : String, count : Int) -> String", code "print(letter_¦to")
    let after (place: string) (name: string) = List.exactlyOne (afterRename [ "a.i", marked place ] name)
    equal (templates.Replace("person", "reader")) (after "|twice(per¦son" "reader")
    equal (templates.Replace("person", "reader")) (after "--- letter (per¦son" "reader")
    inFile (templates + "¦") (fun view _ ->
        let lines = templates.Split '\n'
        let line = Array.findIndex (fun (l: string) -> l.StartsWith "--- letter") lines + 1
        let colored =
            [ for at, length, kind, defines in colors view do
                  if at.Line = line || at.Line = line + 1 then
                      yield $"""{kind} {lines[at.Line - 1].Substring(at.Column - 1, length)}{(if defines then "!" else "")}""" ]
        Assert.Equal<string list>(
            [ "Function letter"; "Parameter person!"; "Type String"; "Parameter count!"; "Type Int"
              "Function twice"; "Parameter person"; "Parameter count" ],
            colored))

[<Fact>]
let ``A new name that changes the meaning of the program is refused`` () =
    let refused (text: string) (name: string) = List.exactlyOne (afterRename [ "a.i", text ] name)
    equal "'user' has no definition, because 'log' takes every label."
        (refused "log = (.. = fields : Int) { fields }\n\nmain = () { print(show(log(us¦er = 3))) }\n" "member")
    equal "With the name 'b', the program would have an error: 'b' is defined more than once in the same block." (refused "main = () {\n\ta¦ = 1\n\tb = 2\n\tprint(show(a + b))\n}\n" "b")
    // The inner name would hide the outer one, without an error.
    equal "Another name would mean something else, because 'b' is defined already."
        (refused "f = (b : Int) -> Int { ((a¦ : Int) { a + b })(1) }\n\nmain = () { print(show(f(1))) }\n" "b")
    equal "'Total' cannot take the place of 'a', whose kind of name starts with a lowercase letter and has no others."
        (refused "main = () {\n\ta¦ = 1\n\tprint(show(a))\n}\n" "Total")
    equal "'map' is defined in the package 'std', which comes with the toolchain."
        (refused "main = () { print(show(arrays.map¦(arrays.of(1), (n) { n }))) }\n" "each")
    equal "Every module has 'arrays'. Import 'std/collections/arrays' to give it another name."
        (refused "main = () { print(show(arr¦ays.of(1))) }\n" "lists")
    // The names of the parameters are a part of the type of a function, so one cannot change alone. The branch that the
    // wrong type leaves unreachable is not the cause.
    let loader =
        "(\n\t(catch) = std/failures,\n)\n\n#Loader = (load = (key : String) -> Int)\n\n"
        + "main = () {\n\toutcome = catch(() { with_loader(() <- (_ : #Loader, fail : #Fail[String]) -> Int { fail.raise(\"no\") }) })\n"
        + "\toutcome |> (#Ok(found)) { print(show(found)) } & (#Error(failure)) { print(failure) }\n}\n\n"
        + "with_loader = [A, N](body : () <- (..N, #Loader) -> A) -> A {\n\tload = (ke¦y : String) -> Int { 1 }\n"
        + "\tbody() <- (#Loader(load = load))\n}\n"
    equal
        "With the name 'fresh_key', the program would have an error: 'load' must be (key : String) -> Int, but it is (fresh_key : String) -> Int."
        (refused loader "fresh_key")

[<Fact>]
let ``The name of a module changes in one file`` () =
    let before = "(\n\tstd/collections/arrays,\n)\n\nmain = () { print(show(arr¦ays.first(arrays.of(1)))) }\n"
    let after = "(\n\txs = std/collections/arrays,\n)\n\nmain = () { print(show(xs.first(xs.of(1)))) }\n"
    equal after (List.exactlyOne (afterRename [ "a.i", before ] "xs"))

[<Fact>]
let ``Imports follow a file or a directory that moves`` () =
    let main = "(\n\tshop/parts/sizes,\n\tw = shop/parts/weights,\n)\n\nmain = () { print(show((sizes.big, w.heavy))) }¦\n"
    let files =
        [ "i.toml", "name = \"shop\"\n"
          "src/parts/sizes.i", "(\n\tbig,\n)\n\nbig = 10\n"
          "src/parts/weights.i", "(\n\theavy,\n)\n\nheavy = 20\n"
          "src/main.i", main ]
    let after (from: string) (upTo: string) =
        let mutable result = ""
        inProject files (fun workspace path _ ->
            let at (name: string) = Path.GetFullPath(Path.Combine(workspace.Folders.Head, name))
            result <- changed workspace path (moved workspace (at from) (at upTo)))
        result
    let main = main.Replace("¦", "")
    equal (main.Replace("sizes", "lengths")) (after "src/parts/sizes.i" "src/parts/lengths.i")
    equal (main.Replace("parts/weights", "loads")) (after "src/parts/weights.i" "src/loads.i")
    equal (main.Replace("shop/parts", "shop/goods")) (after "src/parts" "src/goods")

[<Fact>]
let ``References cross projects`` () =
    let files =
        [ "parts/i.toml", "name = \"parts\"\n"
          "parts/src/sizes.i", "(\n\tbig,\n)\n\nbig¦ = 10\n"
          "shop/i.toml", "name = \"shop\"\n\n[dependencies]\nparts = { path = \"../parts\" }\n"
          "shop/src/main.i", "(\n\tparts/sizes,\n)\n\nmain = () { print(show(sizes.big)) }\n" ]
    inProject files (fun workspace path at ->
        let found = [ for r in references workspace path at false -> string (Path.GetFileName r.Path), r.From.Line ]
        Assert.Equal<(string * int) list>([ "sizes.i", 2; "main.i", 5 ], found))

/// The names that are offered at the cursor, without those of other modules.
let private offered (text: string) : string list =
    inFile text (fun view at ->
        let _, found, _ = complete view at
        [ for s in found do if s.Edits.IsEmpty then yield s.Insert ])

[<Fact>]
let ``Completion knows the scope, the value before a dot, and the call`` () =
    let point = "#Point = (x = Int, y = Int)\n\nmove = (point : #Point, right : Int, up : Int = 0) { #Point(x = point.x + right, y = point.y + up) }\n\n"
    // The names of a block and of the branches around it.
    let names = offered (point + "main = () {\n\torigin = #Point(x = 0, y = 0)\n\tarrays.each(arrays.of(1), (step) { ¦ })\n}\n")
    for name in [ "origin"; "step"; "move"; "main"; "#Point"; "arrays"; "print"; "#Some"; "panic" ] do Assert.Contains(name, names)
    Assert.DoesNotContain("point", names)
    Assert.DoesNotContain("Int", names)
    Assert.Equal<string list>([ "x"; "y" ], offered (point + "main = () { print(show(#Point(x = 1, y = 2).¦)) }\n"))
    // The text after the cursor does not have to parse.
    Assert.Equal<string list>([ "x"; "y" ], offered (point + "main = () {\n\tp = #Point(x = 1, y = 2)\n\tprint(show(p.¦\n}\n\nlast = 1\n"))
    Assert.Equal<string list>([ "x"; "y" ], offered (point + "main = () {\n\tp = #Point(x = 1, y = 2)\n\tq = p.¦\n\tprint(show(q))\n}\n"))
    // A label can have the name of a module that is not imported, such as 'std/sql/drivers'.
    Assert.Equal<string list>([ "x"; "y" ], offered (point + "main = () {\n\tp = (drivers = #Point(x = 1, y = 2))\n\tprint(show(p.drivers.¦))\n}\n"))
    // The labels that the call does not have yet come first.
    Assert.Equal<string list>([ "right = "; "up = " ], List.truncate 2 (offered (point + "main = () { move(#Point(x = 1, y = 2), ¦) }\n")))
    Assert.Equal<string list>([ "right = "; "up = " ], List.truncate 2 (offered (point + "main = () { #Point(x = 1, y = 2) |> move(¦) }\n")))
    Assert.Equal<string list>([ "right = " ], List.truncate 1 (offered (point + "main = () { move(#Point(x = 1, y = 2), up = 1, ¦) }\n")))
    Assert.Equal<string list>([ "y = " ], List.truncate 1 (offered (point + "main = () { print(show(#Point(x = 1, ¦))) }\n")))
    // Only types, where a type is written.
    let types = offered (point + "far = (point : ¦) { point }\n")
    for name in [ "#Point"; "Int"; "String"; "Option" ] do Assert.Contains(name, types)
    Assert.DoesNotContain("move", types)
    Assert.Contains("#Point", offered (point + "far = (point : #Point) { point |> (#P¦) { 1 } }\n"))
    // The keys of a map belong to 'std/collections/maps'.
    Assert.Empty(offered "main = () { print(show(maps.from_array(arrays.of((1, 2))).¦)) }\n")
    // Labels that a function takes with '.. =' have no names that are known.
    let log = "log = (text : String, level = l : Int = 0, .. = fields : Any) { (text, l, fields) }\n\n"
    let labels = offered (log + "main = () { log(\"a\", ¦) }\n")
    Assert.Contains("level = ", labels)
    Assert.DoesNotContain(" = ", labels)
    Assert.Contains("name", offered "f = (thing : (name = String, ..)) { thing.¦ }\n")
    // Nothing in a comment or in a string.
    Assert.Empty(offered (point + "// The ¦\nmain = () { move(#Point(x = 1, y = 2), 1) }\n"))
    Assert.Empty(offered "main = () { print(\"a¦\") }\n")

/// A project whose module 'main' has a text. The module 'prices' exports '#Price' and 'vat'.
let private shop (main: string) =
    [ "i.toml", "name = \"shop\"\n"
      "src/prices.i", "(\n\t#Price(..),\n\tvat,\n)\n\n#Price = (cents = Int)\n\nvat = 19\n"
      "src/prices_test.i", "(\n\tvat_is_low,\n)\n\nvat_is_low = () { () }\n"
      "src/main.i", main ]

[<Fact>]
let ``Completion imports what it offers`` () =
    let after (main: string) (name: string) : string =
        let mutable result = ""
        inProject (shop main) (fun workspace path at ->
            let range, found, _ = complete (workspace.View path).Value at
            match found |> List.filter (fun s -> s.Name = name) with
            | [ s ] -> result <- changed workspace path ({ Range = range; Text = s.Insert } :: s.Edits)
            | several -> Assert.Fail $"'{name}' is offered {several.Length} times.")
        result
    // A module, which the file does not import yet.
    equal "(\n\tshop/prices,\n)\n\n// Starts here.\nmain = () { prices }\n" (after "// Starts here.\nmain = () { pri¦ }\n" "prices")
    // What it exports, with its import among the others in their order.
    equal
        "(\n\tshop/prices,\n\tstd/concurrency/tasks,\n)\n\nmain = () { tasks.map(arrays.of(1), (n) { prices.vat }) }\n"
        (after "(\n\tstd/concurrency/tasks,\n)\n\nmain = () { tasks.map(arrays.of(1), (n) { prices.¦ }) }\n" "vat")
    equal "(\n\t(vat) = shop/prices,\n)\n\nmain = () { print(show(vat)) }\n" (after "main = () { print(show(va¦)) }\n" "vat")
    // Another name of a module that is imported.
    equal
        "(\n\t(#Price, vat) = shop/prices,\n)\n\ntotal = (price : #Price) { price.cents + vat }\n"
        (after "(\n\t(vat) = shop/prices,\n)\n\ntotal = (price : #Pri¦) { price.cents + vat }\n" "#Price")
    // What every module imports without writing it.
    equal "main = () { regex.find }\n" (after "main = () { regex.fi¦ }\n" "find")
    equal "main = () { regex }\n" (after "main = () { reg¦ }\n" "regex")

[<Fact>]
let ``The imports and the exports are completed`` () =
    let modules = offered "(\n\tstd/ar¦\n)\n\nmain = () { print(\"\") }\n"
    Assert.Contains("std/collections/arrays", modules)
    Assert.DoesNotContain("main", modules)
    let names = offered "(\n\t(fir¦) = std/collections/arrays,\n)\n\nmain = () { print(\"\") }\n"
    Assert.Contains("first", names)
    Assert.DoesNotContain("std/collections/arrays", names)
    Assert.Equal<string list>([ "b" ], offered "(\n\ta,\n\t¦\n)\n\na = 1\n\nb = 2\n")

[<Fact>]
let ``The parameters of a call are shown with the one at the cursor`` () =
    let shown (text: string) =
        inFile text (fun view at ->
            match signature view at with
            | None -> ""
            | Some(shapes, active) ->
                let shape = shapes[active]
                match shape.Active with
                | Some n -> let first, last = shape.Parameters[n] in $"{shape.Text} @ {shape.Text.Substring(first, last - first)}"
                | None -> shape.Text)
    let move = "move = (point : Int, right : Int, up : Int = 0) -> Int { point + right + up }\n\n"
    equal "move(point : Int, right : Int, up : Int = _) -> Int @ point : Int" (shown (move + "main = () { move(¦) }\n"))
    equal "move(point : Int, right : Int, up : Int = _) -> Int @ right : Int" (shown (move + "main = () { move(1, ¦) }\n"))
    equal "move(point : Int, right : Int, up : Int = _) -> Int @ right : Int" (shown (move + "main = () { 1 |> move(¦) }\n"))
    equal "move(point : Int, right : Int, up : Int = _) -> Int @ up : Int = _" (shown (move + "main = () { move(1, up = ¦) }\n"))
    let log = "log = (text : String, level = l : Int = 0, .. = fields : Any) { (text, l, fields) }\n\n"
    let taken = "log(String, level = Int = _, .. = Any) -> (String, Int, (.. = Any))"
    equal $"{taken} @ String" (shown (log + "main = () { log(¦) }\n"))
    equal $"{taken} @ level = Int = _" (shown (log + "main = () { log(\"a\", level = ¦) }\n"))
    equal $"{taken} @ .. = Any" (shown (log + "main = () { log(\"a\", user = ¦) }\n"))
    let port = "port = (host : String, number : Int = 80, ..) { (host, number) }\n\n"
    let ignored = "port(host : String, number : Int = _, ..) -> (String, Int)"
    equal $"{ignored} @ number : Int = _" (shown (port + "main = () { port(\"a\", number = ¦) }\n"))
    equal $"{ignored} @ .." (shown (port + "main = () { port(\"a\", 1, user = ¦) }\n"))
    equal "#Some(A) -> #Some[A] @ A" (shown "main = () { print(show(#Some(¦))) }\n")
    equal "" (shown (move + "main = () { ¦ }\n"))

/// The file after a change that is offered for an error at the cursor.
let private fixed' (main: string) (title: string) : string =
    let mutable result = ""
    inProject (shop main) (fun workspace path at ->
        let view = (workspace.View path).Value
        let found = fixes view at at
        match found |> List.tryFind (fun fix -> fix.Title = title) with
        | Some fix -> result <- changed workspace path fix.Changes
        | None ->
            let titles = String.Join(", ", [ for fix in found -> fix.Title ])
            Assert.Fail $"'{title}' is not among: {titles}.")
    result

[<Fact>]
let ``Errors that have one answer are changed`` () =
    equal "(\n\t(vat) = shop/prices,\n)\n\nmain = () { print(show(vat)) }\n"
        (fixed' "main = () { print(show(va¦t)) }\n" "Import 'vat' from 'shop/prices'")
    equal "(\n\tshop/prices,\n)\n\nmain = () { print(show(prices.vat)) }\n"
        (fixed' "main = () { print(show(pri¦ces.vat)) }\n" "Import 'shop/prices'")
    equal "main = () { arrays.each(arrays.of(1), (_n) { print(\"\") }) }\n"
        (fixed' "main = () { arrays.each(arrays.of(1), (n¦) { print(\"\") }) }\n" "Write '_n', which says that it is not used")
    equal "main = () { print(\"\") }\n" (fixed' "(\n\tshop/pri¦ces,\n)\n\nmain = () { print(\"\") }\n" "Remove the unused import")
    equal "(\n\t(vat) = shop/prices,\n)\n\nmain = () { print(show(vat)) }\n"
        (fixed' "(\n\t(#Pri¦ce, vat) = shop/prices,\n)\n\nmain = () { print(show(vat)) }\n" "Remove the unused import")
    equal "(\n\tshop/prices,\n)\n\nmain = () { print(show(prices.vat)) }\n"
        (fixed' "(\n\t(va¦t) = shop/prices,\n)\n\nmain = () { print(show(prices.vat)) }\n" "Remove the unused import")

[<Fact>]
let ``The outline has the definitions, and the labels of types`` () =
    inProject (project "main = () { print(\"\") }¦\n") (fun workspace _ _ ->
        let view = (workspace.View(Path.GetFullPath(Path.Combine(workspace.Folders.Head, "src/shapes.i")))).Value
        let rec shown (o: Outline) : string =
            let children = String.Join(", ", List.map shown o.Children)
            $"{o.Kind} {o.Name}" + (if children = "" then "" else $" ({children})")
        Assert.Equal<string list>(
            [ "Type #Circle (Label radius, Label name)"
              "Type #Square (Label side)"
              "Type Shape"
              "Function area"
              "Function quarter"
              "Value fallback" ],
            List.map shown (outline view))
        Assert.Equal<string list>([ "main" ], [ for name, _, _, _ in search workspace "mn" -> name ]))

[<Fact>]
let ``Names without a type get one as a hint, and each name has a color`` () =
    let text = "¦twice = (n : Int) { n * 2 }\n\nmain = () {\n\tresult = twice(1)\n\tarrays.each(arrays.of(result), (value) { print(show(value)) })\n}\n"
    inFile text (fun view _ ->
        Assert.Equal<string list>([ "4:8 Int"; "5:39 Int" ], [ for at, shown in hints view 1 6 -> $"{at.Line}:{at.Column} {shown}" ])
        let lines = text.Replace("¦", "").Split '\n'
        let word (at: Place) (length: int) =
            let line = lines[at.Line - 1]
            line.Substring(at.Column - 1, length)
        Assert.Equal<string list>(
            [ "Function twice!"; "Parameter n!"; "Type Int"; "Parameter n"; "Function main!"; "Value result!"; "Function twice" ],
            [ for at, length, kind, defines in List.truncate 7 (colors view) -> $"""{kind} {word at length}{(if defines then "!" else "")}""" ]))
