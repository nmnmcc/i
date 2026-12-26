// SPDX-License-Identifier: GPL-3.0-or-later

/// 'i publish' compiles with Native AOT, which analyzes all the code that a program can reach and needs the C
/// compiler and linker of the platform. Without them, these tests are skipped, except where CI runs them.
module I.Tests.PublishTests

open System
open System.Diagnostics
open System.IO
open Xunit
open I.Compiler

let private start (file: string) (arguments: string list) =
    let start = ProcessStartInfo(file, arguments, RedirectStandardOutput = true, RedirectStandardError = true)
    let result = Process.RunAndCaptureText start
    result.ExitStatus.ExitCode, result.StandardOutput, result.StandardError

let private i (arguments: string list) =
    start "dotnet" (Path.Combine(AppContext.BaseDirectory, "i.dll") :: arguments)

/// Runs a command that compiles with Native AOT, and checks that it succeeds and that nothing warned.
let private native (arguments: string list) : string =
    let code, printed, errors = i arguments
    if code <> 0 && errors.Contains "nativeaot-prerequisites" && Environment.GetEnvironmentVariable "CI" <> "true" then
        Assert.Skip "Native AOT needs the C compiler and linker of the platform."
    Assert.True((code = 0), printed + errors)
    Assert.DoesNotContain("warning", errors)
    printed

/// Publishes a file or a project. Returns the executable, after checking that it is the one file of the output.
let private publish (source: string) (output: string) : string =
    let printed = native [ "publish"; source; "-o"; output ]
    // One file to give to someone. The names of any others say what brought them.
    let files = Directory.GetFiles output
    Assert.True((files.Length = 1), String.Join(", ", files |> Array.map Path.GetFileName))
    let executable = files[0]
    Assert.Equal(executable, printed.Trim())
    executable

let private withDirectory (test: string -> unit) =
    let directory = Directory.CreateTempSubdirectory "i-publish-test-"
    try test directory.FullName
    finally directory.Delete true

[<Fact>]
let ``The whole standard library compiles with Native AOT without warnings`` () =
    withDirectory (fun directory ->
        let source = Path.Combine(directory, "everything.i")
        File.WriteAllText(source, StandardLibraryTests.everyExport ())
        let executable = publish source (Path.Combine(directory, "out"))
        Assert.Equal((0, "\n", ""), start executable []))

[<Fact>]
let ``A native executable behaves as the program does`` () =
    withDirectory (fun directory ->
        let source = Support.pathOf "tests/run/fairness.i"
        let executable = publish source directory
        let expected = File.ReadAllText(Path.ChangeExtension(source, ".out"))
        Assert.Equal((0, expected, ""), start executable []))

[<Fact>]
let ``The standard library passes its tests as a native executable`` () =
    // Tests of one system are skipped on the others.
    Assert.Matches(@"^[0-9]+ passed(, [0-9]+ skipped)? \(", native [ "test"; "--native"; "--fresh"; Support.pathOf "pkgs/std" ])

/// The project has C# and F# regions and passes functions across them. It is built before it is published, so that
/// its program is up to date when only the output directory is new.
[<Fact>]
let ``A project that was built can be published`` () =
    withDirectory (fun directory ->
        let source = Support.pathOf "examples/interop"
        let project = Path.Combine(directory, "interop")
        for file in Directory.GetFiles(source, "*", SearchOption.AllDirectories) do
            let relative = Path.GetRelativePath(source, file)
            if relative.EndsWith(".i", StringComparison.Ordinal) || relative.EndsWith(".toml", StringComparison.Ordinal) then
                let target = Path.Combine(project, relative)
                Directory.CreateDirectory(string (Path.GetDirectoryName target)) |> ignore
                File.Copy(file, target)
        let code, printed, errors = i [ "build"; project; "--release" ]
        Assert.True((code = 0), printed + errors)
        let executable = publish project (Path.Combine(directory, "out"))
        let expected = File.ReadAllText(Path.Combine(source, "expected.out"))
        Assert.Equal((0, expected, ""), start executable []))

[<Fact>]
let ``A project is built again when the compiler changes`` () =
    withDirectory (fun directory ->
        Directory.CreateDirectory(Path.Combine(directory, "src")) |> ignore
        File.WriteAllText(Path.Combine(directory, "i.toml"), "name = \"rebuilt\"\n")
        File.WriteAllText(Path.Combine(directory, "src", "main.i"), "main = () { print(\"built\") }\n")
        let build () =
            let code, printed, errors = i [ "build"; directory ]
            Assert.True((code = 0), printed + errors)
        build ()
        // Only the output directory: 'obj' has an assembly of this name as well, and the path of the temporary
        // directory can contain any letters.
        let assembly = Assert.Single(Directory.GetFiles(Path.Combine(directory, "bin"), "rebuilt.dll"))
        // Nothing has changed, so nothing is compiled.
        let first = File.GetLastWriteTimeUtc assembly
        build ()
        Assert.Equal(first, File.GetLastWriteTimeUtc assembly)
        // As if an earlier compiler had built the program: its identity is in what the last build was made of, and in the
        // project that MSBuild built.
        let stamp = Path.Combine(directory, "obj", "build.stamp")
        File.WriteAllLines(stamp, Array.append [| "earlier" |] (Array.tail (File.ReadAllLines stamp)))
        let file = Path.Combine(directory, "obj", "rebuilt.iproj")
        let earlier = Text.RegularExpressions.Regex.Replace(File.ReadAllText file, "<ICompilerIdentity>.*</ICompilerIdentity>", "<ICompilerIdentity>earlier</ICompilerIdentity>")
        File.WriteAllText(file, earlier)
        File.SetLastWriteTimeUtc(file, first.AddMinutes -1.0)
        build ()
        Assert.NotEqual(first, File.GetLastWriteTimeUtc assembly))

[<Fact>]
let ``An F# printf call that a native executable cannot run is reported`` () =
    let text =
        String.concat
            "\n"
            [ "--- fsharp"
              "let strings (s: string) = sprintf \"%s and %-4s 100%%\" s s"
              "let interpolated (n: int64) = printfn $\"%d{n}\""
              "let number (n: int64) = sprintf \"%s: %d\" \"n\" n" ]
    let warning = Assert.Single(I.Cli.Publish.warnings [ Project.script "a.i" text ])
    Assert.StartsWith("a.i(4): warning:", warning)
