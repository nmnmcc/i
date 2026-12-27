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
let commands = [ "lock"; "fetch"; "add"; "remove"; "update"; "list"; "why"; "upgrade" ]

let private manager = Path.Combine(AppContext.BaseDirectory, "pm", "pm.dll")

/// The start of the package manager with arguments. It asks 'dotnet' for the versions of NuGet packages, and finds it
/// under the name that the .NET SDK uses for the one that runs a program.
let private starting (arguments: string list) =
    let start = DotNet.start (manager :: arguments)
    start.Environment["DOTNET_HOST_PATH"] <- DotNet.host
    start

/// Fetches what the lock of a project records, and says whether that worked within 'patience'. The package manager
/// reports on standard error what it does, and its output goes there as well, because standard output can carry the
/// language server's protocol.
let private fetch (patience: TimeSpan) (directory: string) : bool =
    let start = starting [ "fetch"; directory ]
    start.RedirectStandardOutput <- true
    use child = nonNull (Process.Start start)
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

/// Loads a project with 'load', after fetching what its lock records and the cache lacks, for which it waits at most
/// 'patience'.
let private fetching (patience: TimeSpan) (directory: string) (load: unit -> Project.Project) : Project.Project =
    let missing name =
        Lock.fail (Path.Combine(directory, Lock.FileName)) $"The package '{name}' is not in the cache, and 'i fetch' did not bring it."
    try load ()
    with Lock.NotFetched name ->
        let attempt = Path.GetFullPath directory, File.ReadAllText(Path.Combine(directory, Lock.FileName))
        if failed.Contains attempt || not (fetch patience directory) then
            failed.Add attempt |> ignore
            missing name
        else
            try load ()
            with Lock.NotFetched still -> missing still

/// Loads a project, after fetching what its lock records and the cache lacks, for which it waits at most 'patience'.
let loadWithin (patience: TimeSpan) (tests: bool) (directory: string) : Project.Project =
    fetching patience directory (fun () -> Project.load tests directory)

/// Loads a project, after fetching what its lock records and the cache lacks. Ctrl+C ends a fetch that takes too long.
let load (tests: bool) (directory: string) : Project.Project = loadWithin Threading.Timeout.InfiniteTimeSpan tests directory

/// The directory of the project that the arguments of a command name: that of '--project', or for 'lock' and 'fetch'
/// the one that is given without a name.
let private projectOf (arguments: string array) : string =
    let named =
        match arguments[0] with
        | "lock"
        | "fetch" -> arguments |> Array.skip 1 |> Array.tryFind (fun argument -> not (argument.StartsWith '-'))
        | _ ->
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

/// Restores the NuGet packages of a project with 'restore', and says what stops it. The package manager has said already
/// what is wrong with the project.
let private withNuGet (directory: string) (restore: Project.Project -> Result<unit, string>) : bool =
    try
        let project = fetching Threading.Timeout.InfiniteTimeSpan directory (fun () -> Project.dependencies directory)
        match restore project with
        | Ok() -> true
        | Error output ->
            eprintf "%s" output
            false
    with
    | CompileError(_, message, _) ->
        eprintfn "error: %s" message
        false
    | :? IOException as e ->
        eprintfn "error: %s" e.Message
        false

/// Runs a command of the package manager as a process of its own, and waits for it.
let private managed (arguments: string array) : int =
    use child = nonNull (Process.Start(starting (List.ofArray arguments)))
    // Ctrl+C reaches the package manager as well, so this process only waits for it.
    use _ = Console.CancelKeyPress.Subscribe(fun press -> press.Cancel <- true)
    child.WaitForExit()
    child.ExitCode

/// Runs 'lock', 'add', 'remove', or 'update', and then records in the lock file of NuGet what the project asks of it.
/// Where NuGet cannot restore that, 'add', 'remove', and 'update' leave the files of the project as they were.
let private changing (arguments: string array) : int =
    let directory = projectOf arguments
    let files =
        [ for name in [ Project.FileName; Lock.FileName; Build.NuGetLockName ] ->
              let file = Path.Combine(directory, name)
              file, (if File.Exists file then Some(File.ReadAllBytes file) else None) ]
    match managed arguments with
    | 0 when not (withNuGet directory (fun project -> Build.lockPackages project (arguments[0] = "update"))) ->
        if arguments[0] <> "lock" then
            for file, held in files do
                match held with
                | Some bytes -> File.WriteAllBytes(file, bytes)
                | None -> File.Delete file
            eprintfn "error: NuGet cannot restore the packages, so i.toml stays as it was."
        1
    | code -> code

/// Runs a command of the package manager, with what NuGet has to do for it.
let run (arguments: string array) : int =
    let asksForHelp = arguments |> Array.exists (fun argument -> argument = "--help" || argument = "-h")
    match arguments[0] with
    | "lock"
    | "add"
    | "remove"
    | "update" when not asksForHelp -> changing arguments
    | "fetch" when not asksForHelp ->
        match managed arguments with
        | 0 ->
            // The NuGet packages as well, so that a build can do without the network.
            let fetched (project: Project.Project) =
                if project.NuGet.IsEmpty then Ok() else Build.restore project |> Result.map ignore
            if withNuGet (projectOf arguments) fetched then 0 else 1
        | code -> code
    | command ->
        // The package manager reads what NuGet restored, of which only NuGet knows what the packages take themselves.
        if (command = "list" || command = "why") && not asksForHelp then
            withNuGet (projectOf arguments) (fun project ->
                if project.NuGet.IsEmpty then Ok() else Build.restore project |> Result.map ignore)
            |> ignore
        Build.run Environment.CurrentDirectory manager arguments
