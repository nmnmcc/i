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
let commands = [ "lock"; "fetch" ]

let private manager = Path.Combine(AppContext.BaseDirectory, "pm", "pm.dll")

/// Runs a command of the package manager in place of this process.
let run (arguments: string array) : int = Build.run Environment.CurrentDirectory manager arguments

/// Fetches what the lock of a project records, and says whether that worked. The package manager reports on standard
/// error what it does, and its output goes there as well, because standard output can carry the language server's
/// protocol.
let private fetch (directory: string) : bool =
    use child = nonNull (Process.Start(ProcessStartInfo("dotnet", [ manager; "fetch"; directory ], RedirectStandardOutput = true)))
    use errors = Console.OpenStandardError()
    child.StandardOutput.BaseStream.CopyTo errors
    child.WaitForExit()
    child.ExitCode = 0

/// The projects whose packages could not be fetched, with their locks. They are not tried again until the lock changes,
/// so that the editor is not kept waiting, such as without a network.
let private failed = HashSet<string * string>()

/// Loads a project, after fetching what its lock records and the cache lacks.
let load (tests: bool) (directory: string) : Project.Project =
    let missing name =
        Lock.fail (Path.Combine(directory, Lock.FileName)) $"The package '{name}' is not in the cache, and 'i fetch' did not bring it."
    try Project.load tests directory
    with Lock.NotFetched name ->
        let attempt = Path.GetFullPath directory, File.ReadAllText(Path.Combine(directory, Lock.FileName))
        if failed.Contains attempt || not (fetch directory) then
            failed.Add attempt |> ignore
            missing name
        else
            try Project.load tests directory
            with Lock.NotFetched still -> missing still
