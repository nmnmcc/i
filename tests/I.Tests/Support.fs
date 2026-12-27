// SPDX-License-Identifier: GPL-3.0-or-later

module I.Tests.Support

open System
open System.Diagnostics
open System.IO
open System.Reflection
open Xunit
open I.Compiler

let private root =
    let rec find (directory: string) =
        if File.Exists(Path.Combine(directory, "SPEC.md")) then directory
        else find (string (Path.GetDirectoryName directory))
    find AppContext.BaseDirectory

let pathOf (relative: string) = Path.Combine(root, relative)

let private languages =
    lazy
        Languages.Register(I.Languages.CSharp())
        Languages.Register(I.Languages.FSharp())

/// The assemblies that a project references, with those of its NuGet packages, which are restored if they are not here.
let referencesOf (project: Project.Project) : string list =
    match I.Cli.Build.references project with
    | Some found -> found
    | None ->
        match I.Cli.Build.restore project with
        | Ok found -> found
        | Error message -> failwith message

/// The directories of the projects under 'parent' of the repository. A project that was removed or renamed can leave
/// what a build made of it, which is no project.
let projects (parent: string) : string array =
    let left = set [ "bin"; "obj" ]
    Directory.GetDirectories(pathOf parent)
    |> Array.filter (fun directory ->
        Directory.EnumerateFileSystemEntries directory |> Seq.exists (fun e -> not (left.Contains(Path.GetFileName e))))
    |> Array.sort

/// What the tests need before the first of them runs. Their builds do not share the server of MSBuild. Tests run at the
/// same time and end processes, which can leave a server that no longer answers, and then each build takes 1 s longer
/// and says so. NuGet packages are restored once, and not by several tests at the same time. So are the languages
/// registered: if two threads are the first to use a file of F# with static values, one of them can find a value missing.
type Preparations() =
    do
        languages.Force()
        Environment.SetEnvironmentVariable("DOTNET_CLI_USE_MSBUILD_SERVER", "0")
        for packages in [ "pkgs"; "tools"; "examples" ] do
            for directory in projects packages do
                referencesOf (Project.load true directory) |> ignore

[<assembly: AssemblyFixture(typeof<Preparations>)>]
do ()

/// Registers the languages of foreign regions.
let register () = languages.Force()

/// Compiles a program that must be valid, and verifies the IL.
let compileValid (outer: Project.Source list) (sources: Project.Source list) : byte[] =
    register ()
    let image = Compiler.compile Compiler.Debug Verifier.AssemblyName outer sources
    Verifier.check image
    image

/// Runs the top-level definitions of a compiled program in this process.
let evaluate (image: byte[]) =
    let program = nonNull ((Assembly.Load image).GetType "$Program")
    (nonNull (program.GetMethod "Run")).Invoke(null, null) |> ignore

let private runWithFiles (references: string list) (start: string) (arguments: string list) (image: byte[]) =
    let directory = Directory.CreateTempSubdirectory "i-test-"
    try
        let path = Compiler.write directory.FullName Verifier.AssemblyName image references
        let start =
            ProcessStartInfo(
                "dotnet", path :: arguments,
                WorkingDirectory = start, RedirectStandardOutput = true, RedirectStandardError = true)
        // A program that waits for itself would otherwise keep the tests waiting forever.
        let result = Process.RunAndCaptureText(start, TimeSpan.FromMinutes 2.0)
        Assert.False(result.ExitStatus.Canceled, "The program did not end within two minutes.\n" + result.StandardOutput)
        result.ExitStatus.ExitCode, result.StandardOutput, result.StandardError
    finally directory.Delete(recursive = true)

/// Runs a compiled program in a separate process that starts in the given directory, as a user would.
let runIn (start: string) (arguments: string list) (image: byte[]) : int * string * string =
    runWithFiles [] start arguments image

/// Runs a compiled program that needs these assemblies, such as those of NuGet packages.
let runBeside (references: string list) (image: byte[]) = runWithFiles references Environment.CurrentDirectory [] image

let runWith (arguments: string list) (image: byte[]) = runIn Environment.CurrentDirectory arguments image

let run (image: byte[]) = runWith [] image
