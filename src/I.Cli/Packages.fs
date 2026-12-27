// SPDX-License-Identifier: GPL-3.0-or-later

/// Packages of git repositories. The package manager handles them: a program of i in 'tools/pm', which the build of the
/// toolchain compiles into the directory 'pm' beside the command line.
module I.Cli.Packages

open System
open System.Collections.Generic
open System.Diagnostics
open System.IO
open I.Compiler

/// The commands that the package manager runs.
let commands = [ "lock"; "fetch"; "add"; "remove"; "update"; "list"; "why" ]

let private manager = Path.Combine(AppContext.BaseDirectory, "pm", "pm.dll")

/// Fetches what the lock of a project records, and says whether that worked within 'patience'. The package manager
/// reports on standard error what it does, and its output goes there as well, because standard output can carry the
/// language server's protocol.
let private fetch (patience: TimeSpan) (directory: string) : bool =
    use child = nonNull (Process.Start(ProcessStartInfo("dotnet", [ manager; "fetch"; directory ], RedirectStandardOutput = true)))
    use errors = Console.OpenStandardError()
    let copied = child.StandardOutput.BaseStream.CopyToAsync errors
    let ended = child.WaitForExit patience
    // An address that does not answer would keep git waiting.
    if not ended then child.Kill(entireProcessTree = true)
    child.WaitForExit()
    copied.Wait()
    ended && child.ExitCode = 0

/// The projects whose packages could not be fetched, with their locks. They are not tried again until the lock changes,
/// so that the editor is not kept waiting, such as without a network.
let private failed = HashSet<string * string>()

/// Loads a project, after fetching what its lock records and the cache lacks, for which it waits at most 'patience'.
let loadWithin (patience: TimeSpan) (tests: bool) (directory: string) : Project.Project =
    let missing name =
        Lock.fail (Path.Combine(directory, Lock.FileName)) $"The package '{name}' is not in the cache, and 'i fetch' did not bring it."
    try Project.load tests directory
    with Lock.NotFetched name ->
        let attempt = Path.GetFullPath directory, File.ReadAllText(Path.Combine(directory, Lock.FileName))
        if failed.Contains attempt || not (fetch patience directory) then
            failed.Add attempt |> ignore
            missing name
        else
            try Project.load tests directory
            with Lock.NotFetched still -> missing still

/// Loads a project, after fetching what its lock records and the cache lacks. Ctrl+C ends a fetch that takes too long.
let load (tests: bool) (directory: string) : Project.Project = loadWithin Threading.Timeout.InfiniteTimeSpan tests directory

/// The project that the arguments of a command name with '--project', or the current directory.
let private projectOf (arguments: string array) : string =
    let named =
        arguments
        |> Array.indexed
        |> Array.tryPick (fun (at, argument) ->
            if argument = "--project" && at + 1 < arguments.Length then Some arguments[at + 1]
            elif argument.StartsWith("--project=", StringComparison.Ordinal) then Some(argument.Substring 10)
            else None)
        |> Option.defaultValue "."
    if Path.GetFileName named = Project.FileName then
        match string (Path.GetDirectoryName named) with
        | "" -> "."
        | directory -> directory
    else named

/// Restores the NuGet packages of the project that the arguments name, whose own dependencies only NuGet knows. Where
/// the project cannot be loaded, the package manager says why.
let private restore (arguments: string array) =
    try
        let project = load false (projectOf arguments)
        if not project.NuGet.IsEmpty then
            match Build.restore project with
            | Ok _ -> ()
            | Error output -> eprintf "%s" output
    with
    | CompileError _
    | :? IOException -> ()

/// Runs a command of the package manager in place of this process.
let run (arguments: string array) : int =
    match arguments[0] with
    | "list"
    | "why" when not (arguments |> Array.exists (fun a -> a = "--help" || a = "-h")) -> restore arguments
    | _ -> ()
    Build.run Environment.CurrentDirectory manager arguments
