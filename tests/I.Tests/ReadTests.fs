// SPDX-License-Identifier: GPL-3.0-or-later

/// What the calls of '@' have read while a program was compiled is a part of the program.
module I.Tests.ReadTests

open System
open System.IO
open Xunit
open I.Cli
open I.Compiler

/// Runs the command line in a process of its own.
let private command (arguments: string list) : int * string * string =
    let start =
        Diagnostics.ProcessStartInfo(
            "dotnet", Path.Combine(AppContext.BaseDirectory, "i.dll") :: arguments,
            RedirectStandardOutput = true, RedirectStandardError = true)
    let result = Diagnostics.Process.RunAndCaptureText start
    result.ExitStatus.ExitCode, result.StandardOutput, result.StandardError

let private reader = """(
	contents,
	names,
	title,
)

contents = (path : String) <- (files : #Files) -> String { files.read(path) }
names = (path : String) <- (files : #Files) -> Array[String] { files.list(path) }

// Of this package, whatever program uses it.
title = @contents("title.txt")
"""

let private program = """(
	parts/reader,
)

greeting = @reader.contents("greeting.txt")
pages = @reader.names("pages")

main = () { print(reader.title <> ": " <> greeting <> " " <> show(pages)) }
"""

/// Each build replaces files that another one reads.
[<Fact>]
let ``A build waits for another build of the project`` () =
    let directory = Directory.CreateTempSubdirectory "i-turns-"
    try
        Directory.CreateDirectory(Path.Combine(directory.FullName, "src")) |> ignore
        File.WriteAllText(Path.Combine(directory.FullName, "i.toml"), "name = \"turns\"\n")
        File.WriteAllText(Path.Combine(directory.FullName, "src", "main.i"), "main = () { print(\"built\") }\n")
        let start =
            Diagnostics.ProcessStartInfo(
                "dotnet", [ Path.Combine(AppContext.BaseDirectory, "i.dll"); "run"; directory.FullName ],
                RedirectStandardOutput = true, RedirectStandardError = true)
        use child =
            Build.alone (Project.load false directory.FullName) (fun () ->
                let child = nonNull (Diagnostics.Process.Start start)
                Assert.Equal("Waiting for another build of the project.", child.StandardError.ReadLine())
                Assert.False(Directory.Exists(Path.Combine(directory.FullName, "obj")))
                child)
        Assert.Equal("built\n", child.StandardOutput.ReadToEnd())
        child.WaitForExit()
        Assert.Equal(0, child.ExitCode)
    finally directory.Delete true

[<Fact>]
let ``A program is built again when a file has changed that it has read`` () =
    let directory = Directory.CreateTempSubdirectory "i-reads-"
    let path (name: string) = Path.Combine(directory.FullName, name)
    let write (name: string) (text: string) =
        Directory.CreateDirectory(string (Path.GetDirectoryName(path name))) |> ignore
        File.WriteAllText(path name, text)
    try
        write "parts/i.toml" "name = \"parts\"\n"
        write "parts/src/reader.i" reader
        write "parts/title.txt" "One"
        write "shop/i.toml" "name = \"shop\"\n\n[dependencies]\nparts = { path = \"../parts\" }\n"
        write "shop/src/main.i" program
        write "shop/greeting.txt" "hello"
        write "shop/pages/a.html" ""
        let run () = command [ "run"; path "shop" ]
        let built () = File.GetLastWriteTimeUtc(path "shop/obj/Debug/net11.0/shop.dll")
        Assert.Equal((0, "One: hello arrays.of(\"a.html\")\n", ""), run ())
        // Nothing has changed, so nothing is compiled.
        let before = built ()
        Assert.Equal((0, "One: hello arrays.of(\"a.html\")\n", ""), run ())
        Assert.Equal(before, built ())
        // The time of a file says nothing about what it holds.
        write "shop/greeting.txt" "bye"
        File.SetLastWriteTimeUtc(path "shop/greeting.txt", DateTime.UnixEpoch)
        write "shop/pages/b.html" ""
        write "parts/title.txt" "Two"
        Assert.Equal((0, "Two: bye arrays.of(\"a.html\", \"b.html\")\n", ""), run ())
        // What is in a page has no part in the program.
        let before = built ()
        write "shop/pages/a.html" "changed"
        Assert.Equal((0, "Two: bye arrays.of(\"a.html\", \"b.html\")\n", ""), run ())
        Assert.Equal(before, built ())
        // The error has the place of the call.
        File.Move(path "shop/greeting.txt", path "shop/moved.txt")
        let code, output, errors = run ()
        Assert.Equal((1, ""), (code, output))
        Assert.Contains("(5,12): error I0701: 'contents' failed while the program compiled: #NotFound(", errors)
        File.Move(path "shop/moved.txt", path "shop/greeting.txt")
        Assert.Equal((0, "Two: bye arrays.of(\"a.html\", \"b.html\")\n", ""), run ())
    finally directory.Delete true
