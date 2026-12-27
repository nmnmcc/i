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
           for path in Support.projects "examples" do
               yield $"examples/{Path.GetFileName path}" |])

/// The sources of a program, and the assemblies that it needs beside it.
let private load (program: string) =
    let path = Support.pathOf program
    if Directory.Exists path then
        let project = Project.load false path
        let references = Support.referencesOf project
        List.iter Interop.addReference references
        project.Sources, references
    else [ Project.file path ], []

let private expected (program: string) =
    let path = Support.pathOf program
    if Directory.Exists path then Path.Combine(path, "expected.out")
    else string (Path.ChangeExtension(path, ".out"))

[<Theory; MemberData(nameof programs)>]
let ``A program produces the expected output`` (program: string) =
    let sources, references = load program
    let code, output, errors = Support.runBeside references (Support.compileValid [] sources)
    let actual = output + errors + (if code = 0 then "" else $"exit {code}\n")
    if Environment.GetEnvironmentVariable "I_ACCEPT" = "1" then File.WriteAllText(expected program, actual)
    else Assert.Equal(File.ReadAllText(expected program), actual)

/// Compiles a program in the release configuration, which must behave as the debug one does.
[<Theory; MemberData(nameof programs)>]
let ``A release build produces the expected output`` (program: string) =
    Support.register ()
    let sources, references = load program
    let image = Compiler.compile Compiler.Release Verifier.AssemblyName [] sources
    Verifier.check image
    let code, output, errors = Support.runBeside references image
    let actual = output + errors + (if code = 0 then "" else $"exit {code}\n")
    Assert.Equal(File.ReadAllText(expected program), actual)

/// A value of 'Data', at most this deep.
let rec private data (random: Random) (depth: int) : obj =
    let boxed (value: 'T) = nonNull (box value)
    let items most = [| for _ in 1 .. random.Next(most + 1) -> data random (depth - 1) |]
    match random.Next(if depth = 0 then 8 else 12) with
    | 0 -> boxed ([| Int64.MinValue; Int64.MaxValue; 0L; -1L |][random.Next 4])
    | 1 -> boxed (random.NextInt64() >>> random.Next 64)
    | 2 -> boxed ([| Double.PositiveInfinity; Double.NegativeInfinity; Double.NaN; -0.0; Double.Epsilon; Double.MaxValue; 1e15; 1e16 |][random.Next 8])
    | 3 -> boxed (BitConverter.Int64BitsToDouble(random.NextInt64()))
    | 4 -> boxed (float (random.Next 1000) / 8.0)
    // Any code units, of which many are halves of surrogate pairs or cannot be seen.
    | 5 -> boxed (String [| for _ in 1 .. random.Next 5 -> char (random.Next 0x10000) |])
    | 6 -> boxed (String [| for _ in 1 .. random.Next 9 -> "a\"\\\n\r\t\000\u2028\uD83D\uDE00~`"[random.Next 12] |])
    | 7 -> boxed (I.Runtime.Bytes.Own [| for _ in 1 .. random.Next 4 -> byte (random.Next 256) |])
    | 8 -> boxed (items 3)
    | _ ->
        let labels = [ "a"; "b"; "to_text" ] |> List.filter (fun _ -> random.Next 3 = 0)
        let positions = items 3
        let shape = I.Runtime.Shape.Get(0, "", positions.Length, String.Join("\n", labels))
        boxed (I.Runtime.SetValue(shape, Array.append positions [| for _ in labels -> data random (depth - 1) |]))

[<Fact>]
let ``Every value of 'Data' is shown as source that means the same`` () =
    let random = Random 1
    let shown =
        [ for i in 1 .. 400 do
              let value = I.Runtime.Runtime.Show(data random 3)
              match i % 4 with
              | 0 -> yield $"maps.of_array(arrays.of(({i}, {value})))"
              | 1 -> yield $"(sets.of_array(arrays.of({value})), {i})"
              | _ -> yield value ]
    // Short functions, because .NET takes seconds to compile a method that waits in hundreds of places.
    let parts = [ for part in List.chunkBySize 10 shown -> String.Join(", ", [ for source in part -> $"show({source})" ]) ]
    let functions = [ for i, part in List.indexed parts -> $"part_{i} = () {{ print(strings.join(arrays.of({part}), \"\\n\")) }}\n\n" ]
    let calls = [ for i in 0 .. parts.Length - 1 -> $"\tpart_{i}()\n" ]
    let text = String.Join("", functions) + "main = () {\n" + String.Join("", calls) + "}\n"
    let code, output, errors = Support.run (Support.compileValid [] [ Project.script "shown.i" text ])
    Assert.Equal("", errors)
    Assert.Equal(0, code)
    // A program writes UTF-8, which has all that 'show' leaves as it is.
    Assert.Equal(String.Join("\n", shown) + "\n", output)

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
    match (Assert.Throws<CompileErrors>(fun () -> Support.compileValid [] (program "strings.length(2)") |> ignore)) :> exn with
    | CompileErrors [ { Pos = Some pos } ] -> Assert.Equal((5, 23), (pos.Line, pos.Column))
    | _ -> failwith "Unexpected exception."

/// The errors of a program that must not compile.
let private faultsOf (sources: Project.Source list) : Fault list =
    Support.register ()
    match Assert.Throws<CompileErrors>(fun () -> Compiler.check [] sources |> ignore) :> exn with
    | CompileErrors faults -> faults
    | _ -> failwith "Unexpected exception."

let private shapes =
    """(
	area,
	double,
	perimeter,
)

#Circle = (radius = Float)
#Square = (side = Float)

area = (#Circle(radius = r)) { 3.14 * r * r } & (#Square(side = a)) { a * b }

perimeter = (#Circle(radius = r)) { 6.28 * r } & (#Square(side = a) { 4.0 * a }

double = (n : Int) { n * 2.0 }
"""

let private usesShapes =
    """(
	(area, double, perimeter, volume) = many/shapes,
	many/nothing,
)

total = area(#Circle(radius = 1.0)) + 1.0
length = strings.length(2)
around = perimeter(#Circle(radius = 1.0))
half = quarter(1) * 2
twice = (n : Int) { external(n) }
--- csharp
public static long External(long n) => n * tow;
public static long Other(long n) => n.Size;
--- i
main = () {
	print(show(total))
	print(show(double(1)))
	print(show(around + length + half + volume))
	prnt("done")
}
"""

/// Each mistake is reported, and no consequence of one: 'around' uses a function that does not parse, 'total' one with an
/// error, and 'main' a name that its module does not export.
[<Fact>]
let ``All mistakes of a program are reported at once`` () =
    let sources =
        [ "main", usesShapes; "shapes", shapes ]
        |> List.map (fun (name, text) -> { Project.script $"{name}.i" text with Module = $"many/{name}"; Packages = [ "many" ] })
    let found = [ for fault in faultsOf sources -> let pos = fault.Pos.Value in pos.File, pos.Line, pos.Column, fault.Rule ]
    let expected =
        [ 0, 2, 28, "3.14"  // 'volume' is not exported.
          0, 3, 2, "3.13"   // 'many/nothing' does not exist.
          0, 6, 14, "3.10"  // '#Circle' is not imported.
          0, 7, 25, "4.5"   // 2 is not a String.
          0, 8, 20, "3.10"  // '#Circle' again.
          0, 9, 8, "3.10"   // 'quarter' is not defined.
          0, 12, 44, "6.4"  // Two errors of C#.
          0, 13, 39, "6.4"
          0, 19, 2, "3.10"  // 'prnt' is not defined.
          1, 10, 75, "3.10" // 'b' is not defined.
          1, 12, 69, "3.5"  // A parenthesis is missing.
          1, 14, 24, "4.5" ] // An Int and a Float.
    Assert.Equal<(int * int * int * string) list>(expected, found)

[<Fact>]
let ``A report shows ten errors, and how many more there are`` () =
    let source = Project.script "a.i" (String.concat "" [ for n in 1..12 -> $"a{n} = b{n}\n" ])
    let lines = (Compiler.render [ source ] (faultsOf [ source ])).Split Environment.NewLine
    Assert.Equal(31, lines.Length)
    Assert.Equal("a.i(10,7): error I0310: The name 'b10' is not defined.", lines[27])
    Assert.Equal("error: 2 more errors are not shown.", lines[30])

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
        "handler = (request : #Request) <- (files : #Files) -> #Response { http.text(files.read(\"x\")) }\n"
        + "main = () { server.listen(handler, 8080) }\n"
    try
        Support.compileValid [] [ Project.script "handler.i" text ] |> ignore
        Assert.Fail "The program compiled."
    with CompileErrors faults ->
        // As a user sees it, without what tells apart the definitions of different modules.
        let message = Modules.display (List.exactlyOne faults).Message
        Assert.Contains("'handler' needs #Fail[FileError], but it is called with #Fail[#Response].", message)
        Assert.Contains("such as with 'catch'.", message)

[<Fact>]
let ``The entry point is told which services the host provides`` () =
    let text = "#Timer = (now = () -> Int)\nmain = () <- (timer : #Timer) { _ = timer.now(); () }\n"
    try
        Support.compileValid [] [ Project.script "entry.i" text ] |> ignore
        Assert.Fail "The program compiled."
    with CompileErrors faults ->
        let message = Modules.display (List.exactlyOne faults).Message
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
    for project in Support.projects "examples" do
        for file in [ "i.toml"; "README.md"; "expected.out" ] do
            Assert.True(File.Exists(Path.Combine(project, file)), $"{project} has no {file}.")

/// Runs the command line in a process of its own.
let private command (arguments: string list) : int * string * string =
    let start =
        Diagnostics.ProcessStartInfo(
            "dotnet", Path.Combine(AppContext.BaseDirectory, "i.dll") :: arguments,
            RedirectStandardOutput = true, RedirectStandardError = true)
    let result = Diagnostics.Process.RunAndCaptureText start
    result.ExitStatus.ExitCode, result.StandardOutput, result.StandardError

/// A project asks for a package that comes with the toolchain by its name. What that needs from NuGet is there for a
/// check of a project that nobody has built.
[<Fact>]
let ``A project uses a package of the toolchain`` () =
    let directory = Directory.CreateTempSubdirectory "i-toolchain-"
    try
        let write (name: string) (text: string) = File.WriteAllText(Path.Combine(directory.FullName, name), text)
        directory.CreateSubdirectory "src" |> ignore
        write "i.toml" "name = \"reach\"\n\n[dependencies]\nmysql = { toolchain = true }\n"
        write "src/main.i"
            "(\n\tmysql/mysql,\n)\n\nmain = () {\n\tcatch(() { mysql.open(\"mysql://127.0.0.1:1/none\", () { sql.rows(\"select 1\") }) })\n\t|> (#Error(_ : sql.#Unreachable)) { print(\"nobody is there\") }\n\t & (_) { print(\"somebody is there\") }\n}\n"
        Assert.Equal((0, "", ""), command [ "check"; directory.FullName ])
        Assert.Equal((0, "nobody is there\n", ""), command [ "run"; directory.FullName ])
        write "i.toml" "name = \"reach\"\n\n[dependencies]\nyoursql = { toolchain = true }\n"
        let code, _, errors = command [ "check"; directory.FullName ]
        Assert.NotEqual(0, code)
        Assert.Contains("The toolchain has no package 'yoursql'.", errors)
        write "i.toml" "name = \"reach\"\n\n[dependencies]\nmysql = { toolchain = false }\n"
        let _, _, errors = command [ "check"; directory.FullName ]
        Assert.Contains("The dependency 'mysql' must have the form { path = \"...\" } or { toolchain = true }.", errors)
    finally directory.Delete true

/// A program can use only one version of a NuGet package. MSBuild would take the lowest of those that it is given
/// twice, so the project names each package once.
[<Fact>]
let ``A program takes the highest version of a NuGet package that its packages ask for`` () =
    let directory = Directory.CreateTempSubdirectory "i-nuget-"
    try
        let write (name: string) (text: string) =
            let path = Path.Combine(directory.FullName, name)
            Directory.CreateDirectory(string (Path.GetDirectoryName path)) |> ignore
            File.WriteAllText(path, text)
        let package (name: string) (manifest: string) =
            write $"{name}/i.toml" $"name = \"{name}\"\n{manifest}"
            write $"{name}/src/{name}.i" "one = 1\n"
        let dependencies = "\n[dependencies]\nold = { path = \"../old\" }\nnew = { path = \"../new\" }\n"
        package "app" (dependencies + "\n[packages]\n\"Some.Library\" = \"10.0.0-rc.2\"\nOther = \"[2.0]\"\n")
        package "old" "\n[packages]\n\"some.library\" = \"9.0.0\"\nOther = \"[2.0]\"\n"
        package "new" "\n[packages]\n\"Some.Library\" = \"10.0.0\"\n"
        let packages () = (Project.load false (Path.Combine(directory.FullName, "app"))).Packages
        Assert.Equal<string * string>([ "Some.Library", "10.0.0"; "Other", "[2.0]" ], packages ())
        package "new" "\n[packages]\nOther = \"3.0\"\n"
        let message =
            try
                packages () |> ignore
                ""
            with CompileError(_, message, _) -> message
        Assert.Contains("cannot be one: 'app' asks for '[2.0]', 'old' asks for '[2.0]', 'new' asks for '3.0'.", message)
    finally directory.Delete true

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
        let run () = command [ "run"; directory.FullName ]
        let code, output, _ = run ()
        Assert.Equal((0, File.ReadAllText(Path.Combine(source, "expected.out"))), (code, output))
        File.WriteAllText(Path.Combine(directory.FullName, "src", "main.i"), "main = () { print(missing) }\n")
        let code, output, errors = run ()
        Assert.Equal((1, ""), (code, output))
        Assert.Contains("error I0310: The name 'missing' is not defined.", errors)
        Assert.Contains("print(missing)", errors)
    finally
        temporary.Delete true

/// MSBuild takes a second to find that nothing has changed, so a build of the same does not ask it.
[<Fact>]
let ``A project is built again only when something that it is made of changes`` () =
    let directory = Directory.CreateTempSubdirectory "i-again-"
    try
        let write (name: string) (text: string) = File.WriteAllText(Path.Combine(directory.FullName, name), text)
        directory.CreateSubdirectory "src" |> ignore
        write "i.toml" "name = \"again\"\n"
        write "greeting.txt" "one"
        write "src/main.i" "load = () <- (files : #Files) -> String { files.read(\"greeting.txt\") }\n\ngreeting = @load()\n\nmain = () { print(greeting) }\n"
        let run () = command [ "run"; directory.FullName ]
        let stamp = Path.Combine(directory.FullName, "obj", "build.stamp")
        Assert.Equal((0, "one\n", ""), run ())
        let built = File.GetLastWriteTimeUtc stamp
        Assert.Equal((0, "one\n", ""), run ())
        Assert.Equal(built, File.GetLastWriteTimeUtc stamp)
        // A file that the program has read while it was compiled.
        write "greeting.txt" "two"
        Assert.Equal((0, "two\n", ""), run ())
        write "src/main.i" "main = () { print(\"three\") }\n"
        Assert.Equal((0, "three\n", ""), run ())
        File.Delete(Path.Combine(directory.FullName, "bin", "I.Runtime.dll"))
        Assert.Equal((0, "three\n", ""), run ())
        // A build of the other configuration writes the same files, so what ran last is built again.
        Assert.Equal(0, command [ "build"; "--release"; directory.FullName ] |> fun (code, _, _) -> code)
        let released = File.GetLastWriteTimeUtc stamp
        Assert.Equal((0, "three\n", ""), run ())
        Assert.NotEqual(released, File.GetLastWriteTimeUtc stamp)
    finally
        directory.Delete true

[<Fact>]
let ``The command line says its version`` () =
    let code, output, errors = command [ "--version" ]
    Assert.Equal((0, ""), (code, errors))
    Assert.Matches(@"^\d+\.\d+\.\d+", output)
