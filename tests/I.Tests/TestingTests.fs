// SPDX-License-Identifier: GPL-3.0-or-later

/// 'i test', and the tests that the packages and the examples have in test modules.
module I.Tests.TestingTests

open System
open System.IO
open System.Text.Json
open Xunit
open I.Compiler

let packages =
    TheoryData<string>(
        [| for parent in [ "pkgs"; "tools"; "examples" ] do
               for directory in Support.projects parent do
                   let source = Path.Combine(directory, "src")
                   if Directory.Exists source && Directory.EnumerateFiles(source, "*_test.i", SearchOption.AllDirectories) |> Seq.isEmpty |> not then
                       yield $"{parent}/{Path.GetFileName directory}" |])

let private commandWith (variables: (string * string) list) (directory: string) (arguments: string list) =
    let start =
        Diagnostics.ProcessStartInfo(
            "dotnet", Path.Combine(AppContext.BaseDirectory, "i.dll") :: "test" :: arguments,
            WorkingDirectory = directory, RedirectStandardOutput = true, RedirectStandardError = true)
    for name, value in variables do start.Environment[name] <- value
    let result = Diagnostics.Process.RunAndCaptureText(start, TimeSpan.FromMinutes 2.0)
    Assert.False(result.ExitStatus.Canceled, "'i test' did not end within two minutes.\n" + result.StandardOutput)
    result.ExitStatus.ExitCode, result.StandardOutput, result.StandardError

let private command = commandWith []

/// The command runs the tests of a project with NuGet packages, which stand beside the program that it builds.
[<Theory; MemberData(nameof packages)>]
let ``The tests of a package pass`` (package: string) =
    let project = Project.load true (Support.pathOf package)
    let code, output, errors =
        if project.NuGet.IsEmpty then
            Support.runIn project.Directory [] (Support.compileValid [] project.Sources)
        else
            command project.Directory [ "--fresh" ]
    Assert.True((code = 0), output + errors)

/// A project with a test for each way in which one can end, below a directory that is deleted afterward.
let private tried (use': string -> unit) =
    let directory = Directory.CreateTempSubdirectory "i-test-command-"
    try
        let write (name: string) (text: string) = File.WriteAllText(Path.Combine(directory.FullName, name), text)
        Directory.CreateDirectory(Path.Combine(directory.FullName, "src")) |> ignore
        write "i.toml" "name = \"tried\"\n"
        write "src/parts.i" "(\n\tpart,\n\t#Broken(..),\n)\n\n#Broken = (name = String)\n\npart = (n : Int) -> Int {\n\t@if(n > 2, raise(#Broken(name = \"gear\")), n)\n}\n"
        write
            "src/parts_test.i"
            """(
	(part) = tried/parts,
)

(
	passes,
	writes_and_fails,
	panics,
	does_not_expect_a_failure,
	waits_for_nobody,
	waits_for_nobody_in_a_cleanup,
	is_too_slow,
	never_returns,
	is_skipped,
	has_steps,
	starts_a_task_that_panics,
	has_a_property,
	starts_a_task_that_fails,
	waits_for_a_failed_task_later,
)

--- csharp
public static void Hang() { System.Threading.Thread.Sleep(System.Threading.Timeout.Infinite); }

--- i
passes = () { testing.equal(part(1), 1) }

writes_and_fails = () {
	print("a line")
	testing.equal(
		part(1),
		part(2),
	)
}

panics = () { testing.equal(arrays.at(arrays.of(1), 7), 1) }

does_not_expect_a_failure = () { testing.equal(part(3), 3) }

waits_for_nobody = () {
	_ = queues.unbounded[Int]().take()
	()
}

waits_for_nobody_in_a_cleanup = () { ensure(() { () }, waits_for_nobody) }

is_too_slow = () <- (clock : #Clock) { testing.step("the slow part", () { testing.real(() { clock.sleep(60000) }) }) }

never_returns = () { hang() }

is_skipped = () { testing.skip("There is no printer.") }

has_steps = () { testing.each(arrays.of(1, 2, 3), (n) { testing.check(n != 2, "It is two.") }) }

starts_a_task_that_panics = () <- (clock : #Clock) {
	_ = tasks.start(() { panic("in the background") })
	clock.sleep(1000)
}

has_a_property = () {
	testing.property(schemas.int, (n) { testing.check(n < 10, "It is not less than 10.") })
}

starts_a_task_that_fails = () <- (clock : #Clock) {
	_ = tasks.start(() { testing.equal(part(1), 2) })
	clock.sleep(1000)
}

waits_for_a_failed_task_later = () <- (clock : #Clock) {
	task = tasks.start(() { raise("late") })
	clock.sleep(1000)
	testing.equal(testing.raises(task.join), "late")
}
"""
        use' directory.FullName
    finally
        directory.Delete true

/// The time of a test is different in every run.
let private withoutTimes (text: string) = Text.RegularExpressions.Regex.Replace(text, @" \([0-9.]+m?s\)", "")

[<Fact>]
let ``The command reports every way in which a test can end`` () =
    tried (fun directory ->
        let code, output, errors = command directory [ "--timeout"; "1"; "--verbose" ]
        Assert.Equal((1, ""), (code, errors))
        let source = Path.Combine("src", "parts_test.i")
        let expected =
            $"""passed tried/parts_test/passes
failed tried/parts_test/writes_and_fails
    Expected 2, but got 1.
    at {source}(30,15)
    It wrote:
        a line
failed tried/parts_test/panics
    arrays.at: the index 7 is out of range.
    at {source}(36,38)
failed tried/parts_test/does_not_expect_a_failure
    #Broken(name = "gear")
    at {Path.Combine("src", "parts.i")}(9,18)
    at {source}(38,52)
failed tried/parts_test/waits_for_nobody
    Every task waits for another one, so none of them can go on.
failed tried/parts_test/waits_for_nobody_in_a_cleanup
    Every task waits for another one, so none of them can go on.
failed tried/parts_test/is_too_slow
    It did not end within 1s.
failed tried/parts_test/is_too_slow/the slow part
    It did not end within 1s.
failed tried/parts_test/never_returns
    It did not end within 1s.
skipped tried/parts_test/is_skipped
    There is no printer.
failed tried/parts_test/has_steps
    One of its steps failed.
passed tried/parts_test/has_steps/1
failed tried/parts_test/has_steps/2
    It is two.
    at {source}(53,70)
passed tried/parts_test/has_steps/3
failed tried/parts_test/starts_a_task_that_panics
    in the background
    at {source}(56,28)
failed tried/parts_test/has_a_property
    It is not less than 10.
    at {source}(61,51)
    at {source}(61,18)
    It wrote:
        With 10
failed tried/parts_test/starts_a_task_that_fails
    A task failed, and nothing was waiting for it: "Expected 2, but got 1."
passed tried/parts_test/waits_for_a_failed_task_later
4 passed, 13 failed, 1 skipped
"""
        Assert.Equal(expected.ReplaceLineEndings "\n", withoutTimes output)
        // What was built is not built again, and the other commands do not see the tests.
        let code, output, _ = command directory [ "--filter"; "passes" ]
        Assert.Equal((0, "1 passed, all cached\n"), (code, withoutTimes output))
        let code, output, errors = command directory [ "--filter"; "nothing"; "." ]
        Assert.Equal((0, "0 passed\n"), (code, withoutTimes output))
        Assert.Equal("No test has a name that contains 'nothing'.\n", errors)
        // Every value with which a property fails leads to the simplest one.
        for seed in [ "7"; "-3" ] do
            let code, output, _ = command directory [ "--filter"; "property"; "--seed"; seed ]
            Assert.Equal(1, code)
            Assert.Contains("With 10\n", output)
        let code, output, _ = command directory [ "--filter"; "has_steps"; "--json" ]
        Assert.Equal(1, code)
        let lines = [ for line in output.TrimEnd().Split '\n' -> JsonDocument.Parse(line).RootElement ]
        let text (name: string) (line: JsonElement) = string (line.GetProperty(name).GetString())
        Assert.Equal(5, lines.Length)
        Assert.Equal<string list>(
            [ "failed"; "passed"; "failed"; "passed" ], [ for line in List.truncate 4 lines -> text "outcome" line ])
        Assert.Equal("tried/parts_test/has_steps/2", text "test" lines[2])
        Assert.Equal("It is two.", text "message" lines[2])
        Assert.Equal(2, lines[4].GetProperty("failed").GetInt32()))

let private calls =
    """(
	asks,
	computes,
)

--- csharp
public static long Processors() => System.Environment.ProcessorCount;
--- csharp pure
public static long Twice(long n) => 2 * n;
--- i
asks = () { testing.check(processors() > 0, "There is no processor.") }

computes = () { testing.equal(twice(2), 4) }
"""

[<Fact>]
let ``A test that calls a foreign function runs again unless the region is pure`` () =
    let directory = Directory.CreateTempSubdirectory "i-test-foreign-"
    try
        let path (name: string) = Path.Combine(directory.FullName, name)
        Directory.CreateDirectory(path "src") |> ignore
        File.WriteAllText(path "i.toml", "name = \"tried\"\n")
        File.WriteAllText(path "src/calls_test.i", calls)
        let report () =
            let code, output, errors = command directory.FullName [ "--verbose" ]
            Assert.Equal((0, ""), (code, errors))
            List.ofArray ((withoutTimes output).TrimEnd().Split '\n')
        Assert.Equal<string list>(
            [ "passed tried/calls_test/asks"; "passed tried/calls_test/computes"; "2 passed" ], report ())
        Assert.Equal<string list>(
            [ "passed tried/calls_test/asks"; "passed tried/calls_test/computes (cached)"; "2 passed, 1 of them cached" ],
            report ())
    finally directory.Delete true

[<Fact>]
let ``A snapshot is written when it is asked for`` () =
    let directory = Directory.CreateTempSubdirectory "i-test-snapshot-"
    try
        let path (name: string) = Path.Combine(directory.FullName, name)
        Directory.CreateDirectory(path "src") |> ignore
        File.WriteAllText(path "i.toml", "name = \"tried\"\n")
        let write (lines: string) =
            let text = $"arrays.init(20, (n) {{ show(n) }}) |> strings.join(\"\\n\") |> strings.replace(\"7\", \"{lines}\")"
            File.WriteAllText(
                path "src/list_test.i",
                $"(\n\tlisted,\n)\n\nlisted = () {{ testing.snapshot({text}, \"numbers/list.txt\") }}\n")
        // The first line of the report, and what follows it without the places.
        let report (arguments: string list) =
            let code, output, errors = command directory.FullName arguments
            let lines = (withoutTimes output).TrimEnd().Split '\n' |> Array.filter (fun line -> not (line.StartsWith "    at "))
            code, String.concat "\n" lines, errors
        write "7"
        let missing = "failed tried/list_test/listed\n    There is no snapshot 'numbers/list.txt'. 'i test --update' writes it.\n0 passed, 1 failed"
        Assert.Equal((1, missing, ""), report [])
        Assert.Equal((0, "1 passed", "wrote snapshots/numbers/list.txt\n"), report [ "--update" ])
        Assert.StartsWith("0\n1\n2\n", File.ReadAllText(path "snapshots/numbers/list.txt"))
        Assert.Equal((0, "1 passed", ""), report [ "--update" ])
        // The other line endings of a checkout on Windows are not a difference.
        File.WriteAllText(path "snapshots/numbers/list.txt", (File.ReadAllText(path "snapshots/numbers/list.txt")).Replace("\n", "\r\n"))
        Assert.Equal((0, "1 passed", ""), report [])
        Assert.Equal((0, "1 passed, all cached", ""), report [])
        write "seven\\neight"
        let changed =
            """failed tried/list_test/listed
    The text is not that of the snapshot 'numbers/list.txt':
    ...
      4
      5
      6
    - 7
    + seven
    + eight
      8
      9
      10
    ...
      14
      15
      16
    - 17
    + 1seven
    + eight
      18
      19
0 passed, 1 failed"""
        Assert.Equal((1, changed.ReplaceLineEndings "\n", ""), report [])
    finally directory.Delete true

[<Fact>]
let ``A benchmark is measured when it is asked for`` () =
    let directory = Directory.CreateTempSubdirectory "i-test-bench-"
    try
        let path (name: string) = Path.Combine(directory.FullName, name)
        Directory.CreateDirectory(path "src") |> ignore
        File.WriteAllText(path "i.toml", "name = \"tried\"\n")
        File.WriteAllText(
            path "src/list_test.i",
            "(\n\tmade,\n)\n\nmade = () {\n\ttesting.benchmark(\"1,000 numbers\", () { arrays.range(0, 1000) })\n\t\
             testing.benchmark(\"wrong\", () { testing.equal(1, 2) })\n}\n")
        let failed = "failed tried/list_test/made/wrong\n    Expected 2, but got 1.\n"
        let code, output, _ = command directory.FullName []
        Assert.Equal(1, code)
        Assert.StartsWith("failed tried/list_test/made\n    One of its steps failed.\n" + failed, withoutTimes output)
        Assert.EndsWith("\n1 passed, 2 failed\n", withoutTimes output)
        // An array of 1,000 numbers takes 8 KB, and each of the numbers can take 24 bytes.
        let code, output, _ = command directory.FullName [ "--bench" ]
        Assert.Equal(1, code)
        Assert.Contains("\n" + failed, withoutTimes output)
        let time = "[0-9.]+ (ns|µs|ms|s)"
        let line = $@"^tried/list_test/made/1,000 numbers: {time} \({time} to {time}\), ([0-9]+) bytes$"
        let found = Text.RegularExpressions.Regex.Match(output, line, Text.RegularExpressions.RegexOptions.Multiline)
        Assert.True(found.Success, output)
        Assert.InRange(int found.Groups[4].Value, 8000, 50000)
        let _, output, _ = command directory.FullName [ "--bench"; "--json" ]
        let measured = output.Split '\n' |> Array.find (fun line -> line.Contains "1,000 numbers")
        let result = Text.Json.JsonDocument.Parse(measured).RootElement
        let number (name: string) = result.GetProperty(name).GetDouble()
        Assert.True(0.0 < number "least" && number "least" <= number "nanoseconds" && number "nanoseconds" <= number "most")
    finally directory.Delete true

[<Fact>]
let ``The statements that no test has reached are reported`` () =
    let directory = Directory.CreateTempSubdirectory "i-test-coverage-"
    try
        let path (name: string) = Path.Combine(directory.FullName, name)
        Directory.CreateDirectory(path "src") |> ignore
        File.WriteAllText(path "i.toml", "name = \"tried\"\n")
        File.WriteAllText(
            path "src/numbers.i",
            """(
	describe,
	twice,
	never,
)

// A macro runs while the program is compiled.
twice = (value : #Syntax) {
	value.0 == "Int" |> (#True()) {
		`{ ~value + ~value }
	} & (#False()) {
		panic("not a literal")
	}
}

// The value of a branch starts where its first operand does, not at the operator.
describe = (n : Int) -> String {
	small = n < 10 && n
		> 5
	n
	|> (0) { "zero" }
	 & (_ ? small) {
		"small"
			<> "!"
	 }
	 & (_) {
		text = show(n)
		text <> text
	 }
}

never = () {
	print("never")
	()
}
"""
        )
        File.WriteAllText(
            path "src/numbers_test.i",
            """(
	(describe, twice) = tried/numbers,
)

(
	zero,
	doubled,
)

zero = () { testing.equal(describe(0), "zero") }

doubled = () { testing.equal(@twice(2), 4) }
"""
        )
        let code, output, errors = command directory.FullName [ "--coverage" ]
        // Line 18 has two statements: the definition, and the second operand of '&&', which has to be computed for 0.
        let expected =
            """Statements that no test has reached:
    src/numbers.i: 12, 23-34
50.0% of the statements were reached, 6 of 12
2 passed
"""
        Assert.Equal((0, expected.ReplaceLineEndings "\n", ""), (code, withoutTimes output, errors))
        let lines =
            File.ReadAllLines(path "obj/test/coverage.lcov")
            |> Array.filter (fun line -> line.StartsWith "DA:" && line.EndsWith ",0")
        Assert.Equal<string[]>([| "DA:12,0"; "DA:23,0"; "DA:27,0"; "DA:28,0"; "DA:33,0"; "DA:34,0" |], lines)
        let _, output, _ = command directory.FullName [ "--coverage"; "--json" ]
        Assert.Contains("{\"file\":\"src/numbers.i\",\"missed\":6,\"missed_lines\":\"12, 23-34\",\"reached\":6}\n", output)
        for other in [ "--release"; "--bench"; "--native" ] do
            let code, _, errors = command directory.FullName [ "--coverage"; other ]
            Assert.NotEqual(0, code)
            Assert.StartsWith($"'{other}' makes a release build, which does not note what runs.", errors)
    finally directory.Delete true

[<Fact>]
let ``The tests run again after each change`` () =
    let directory = Directory.CreateTempSubdirectory "i-test-watch-"
    let other = Directory.CreateTempSubdirectory "i-test-watch-other-"
    let path (name: string) = Path.Combine(directory.FullName, name)
    Directory.CreateDirectory(path "src") |> ignore
    File.WriteAllText(path "i.toml", "name = \"tried\"\n")
    let source (body: string) = $"(\n\tone,\n)\n\none = () {{\n\t{body}\n}}\n"
    File.WriteAllText(path "src/a_test.i", source "testing.equal(1, 1)")
    // One pipe for standard output and standard error keeps their lines in the order in which they were written.
    let mutable reading = Unchecked.defaultof<Microsoft.Win32.SafeHandles.SafeFileHandle>
    let mutable writing = Unchecked.defaultof<Microsoft.Win32.SafeHandles.SafeFileHandle>
    Microsoft.Win32.SafeHandles.SafeFileHandle.CreateAnonymousPipe(&reading, &writing)
    let reading, writing = reading, writing
    let start =
        Diagnostics.ProcessStartInfo(
            "dotnet", [ Path.Combine(AppContext.BaseDirectory, "i.dll"); "test"; "--watch" ],
            WorkingDirectory = directory.FullName, StandardOutputHandle = writing, StandardErrorHandle = writing)
    use child = nonNull (Diagnostics.Process.Start start)
    // The other end closes when the last process that writes has ended.
    writing.Dispose()
    use lines = new Collections.Concurrent.BlockingCollection<string>()
    let read () =
        use reader = new StreamReader(new FileStream(reading, FileAccess.Read, 1))
        let mutable line = reader.ReadLine()
        while not (isNull line) do
            lines.Add(nonNull line)
            line <- reader.ReadLine()
    let reader = Threading.Thread(read, IsBackground = true)
    reader.Start()
    /// Waits for lines that end like this, in any order. Lines before the last change do not count: the system can report one
    /// change of a file twice, and the second time ends the run. A line can start with the path of the directory, which has
    /// more than one name on macOS.
    let expect (expected: string list) =
        let mutable read = []
        let come (line: string) = read |> List.exists (fun (other: string) -> other.EndsWith line)
        while not (List.forall come expected) do
            let mutable line = ""
            let more = lines.TryTake(&line, TimeSpan.FromMinutes 1.0)
            let wanted = String.concat "\n" expected
            let found = String.concat "\n" (List.rev read)
            Assert.True(more, $"These lines did not come:\n{wanted}\nThe last ones were:\n{found}")
            if line.StartsWith "Changed: " then read <- []
            read <- withoutTimes line :: read
    let write (name: string) (text: string) =
        // A file that gets its name when it is complete is one change, and not one for each step of writing it.
        File.WriteAllText(path "next", text)
        File.Move(path "next", path name, true)
        expect [ "Changed: " + name ]
    let change (name: string) (text: string) (expected: string list) =
        write (Path.Combine("src", name)) text
        expect expected
    let waiting = "Waiting for a change."
    try
        expect [ "1 passed"; waiting ]
        change "a_test.i" (source "testing.equal(1, 2)")
            [ "failed tried/a_test/one"; "    Expected 2, but got 1."; "0 passed, 1 failed"; waiting ]
        // A program with an error is not run, and the next change is awaited.
        change "a_test.i" (source "testing.equal(1, two)")
            [ Path.Combine("src", "a_test.i") + "(6,19): error I0310: The name 'two' is not defined."; waiting ]
        // A run that takes long does not hold up the next change.
        change "a_test.i" (source "testing.real(() <- (clock : #Clock) {\n\t\tprint(\"asleep\")\n\t\tclock.sleep(600000)\n\t})") [ "asleep" ]
        change "a_test.i" (source "testing.equal(2, 2)") [ "1 passed"; waiting ]
        change "b_test.i" (source "testing.equal(3, 3)") [ "2 passed, 1 of them cached"; waiting ]
        // A file that the program reads while it is compiled, which is not there at first, and one outside the package.
        for name in [ "data.txt"; Path.Combine("..", other.Name, "data.txt") ] do
            let reads = "text = (path : String) <- (files : #Files) -> String { files.read(path) }"
            let read = $"{reads}\none = () {{ testing.equal(@text(\"{name.Replace('\\', '/')}\"), \"1\") }}\n"
            change "b_test.i" ("(\n\tone,\n)\n\n" + read) [ "data.txt\")"; waiting ]
            for text, expected in [ "1", "2 passed, 1 of them cached"; "2", "1 passed, all cached, 1 failed" ] do
                write name text
                expect [ expected; waiting ]
    finally
        child.Kill true
        child.WaitForExit()
        reader.Join()
        directory.Delete true
        other.Delete true

[<Fact>]
let ``A package without tests says so`` () =
    let code, output, _ = command (Support.pathOf "examples/packages") []
    Assert.Equal(0, code)
    Assert.StartsWith("The package 'packages' has no tests.", output)

/// A class of its own, which xunit runs at the same time as the others.
module Kept =
    [<Fact>]
    let ``A test runs again when something has changed on which it depends`` () =
        let directory = Directory.CreateTempSubdirectory "i-test-cache-"
        try
            let write (name: string) (text: string) =
                let path = Path.Combine(directory.FullName, name)
                Directory.CreateDirectory(string (Path.GetDirectoryName path)) |> ignore
                File.WriteAllText(path, text)
            write "i.toml" "name = \"tried\"\n"
            write "data/one.txt" "1"
            write "src/one.i" "(\n\tone,\n)\n\none = 1\n"
            write "src/two.i" "(\n\t(one) = tried/one,\n)\n\n(\n\ttwo,\n)\n\ntwo = one + one\n"
            write "src/one_test.i"
                """(
	(one) = tried/one,
)

(
	is_in_a_file,
)

is_in_a_file = () {
	testing.step("read", () { testing.equal(testing.real(() <- (files : #Files) { files.read("data/one.txt") }), show(one)) })
}
"""
            // The program has the second file from when it is compiled.
            write "data/two.txt" "2"
            write "src/two_test.i"
                """(
	(two) = tried/two,
)

(
	is_two,
)

text = (path : String) <- (files : #Files) -> String { files.read(path) }
is_two = () { testing.equal(show(two), @text("data/two.txt")) }
"""
            write "src/other_test.i"
                "(\n\tis_not_set,\n)\n\nis_not_set = () {\n\ttesting.equal(testing.real(() <- (process : #Process) { process.variable(\"TRIED\") }), #Some(\"1\"))\n}\n"
            let mutable variable = "1"
            let report (arguments: string list) =
                let _, output, errors = commandWith [ "TRIED", variable ] directory.FullName arguments
                Assert.Equal("", errors)
                (withoutTimes output).TrimEnd()
            let last (arguments: string list) = Array.last ((report arguments).Split '\n')
            Assert.Equal("4 passed", report [])
            let cached =
                [ "passed tried/one_test/is_in_a_file (cached)"
                  "passed tried/one_test/is_in_a_file/read (cached)"
                  "passed tried/other_test/is_not_set (cached)"
                  "passed tried/two_test/is_two (cached)"
                  "4 passed, all cached" ]
            Assert.Equal<string list>(cached, List.ofArray ((report [ "--verbose" ]).Split '\n'))
            // The directory in which the command runs makes no difference.
            let _, output, _ = commandWith [ "TRIED", "1" ] (Path.GetTempPath()) [ directory.FullName; "--json" ]
            let lines = [ for line in output.TrimEnd().Split '\n' -> JsonDocument.Parse(line).RootElement ]
            Assert.Equal<int list>([ 4; 4; 0 ], [ for name in [ "passed"; "cached"; "failed" ] -> (List.last lines).GetProperty(name).GetInt32() ])
            Assert.True(lines[0].GetProperty("cached").GetBoolean())
            // The code of a module on which only one test depends, and then of one on which two depend.
            write "src/two.i" "(\n\t(one) = tried/one,\n)\n\n(\n\ttwo,\n)\n\ntwo = one * 2\n"
            Assert.Equal("4 passed, 3 of them cached", report [])
            write "src/one.i" "(\n\tone,\n)\n\none = 2 - 1\n"
            Assert.Equal("4 passed, 1 of them cached", report [])
            // A failure is not kept, and what has passed before with the same file still holds.
            write "data/one.txt" "2"
            Assert.Equal("2 passed, all cached, 2 failed", last [])
            Assert.Equal("2 passed, all cached, 2 failed", last [])
            write "data/one.txt" "1"
            Assert.Equal("4 passed, 2 of them cached", last [])
            variable <- "2"
            Assert.Equal("3 passed, all cached, 1 failed", last [])
            variable <- "1"
            // A run of some of the tests keeps what is known of the others.
            Assert.Equal("1 passed", report [ "--filter"; "other" ])
            Assert.Equal("4 passed, all cached", report [])
            write "data/two.txt" "3"
            Assert.Equal("3 passed, all cached, 1 failed", last [])
            write "data/two.txt" "2"
            Assert.Equal("4 passed, 3 of them cached", last [])
            for option in [ [ "--fresh" ]; [ "--update" ]; [ "--seed"; "1" ] ] do Assert.Equal("4 passed", report option)
            Assert.Equal("4 passed", last [ "--coverage" ])
        finally directory.Delete true
