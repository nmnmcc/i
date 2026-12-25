// SPDX-License-Identifier: GPL-3.0-or-later

/// 'i test --watch': the tests of a project run again after each change of its sources. The compiler stays in memory
/// between the runs, which makes it several times as fast as one that has to start.
module I.Cli.Watch

open System
open System.Collections.Concurrent
open System.Diagnostics
open System.IO
open I.Compiler

/// What a build with MSBuild has provided for a project: its references, and the shared frameworks of .NET.
type private Provided =
    { Project: string * string list * (string * string) list
      Frameworks: string list }

/// The directories of the packages of a project, without those of the packages that come with the toolchain.
let private packages (project: Project.Project) =
    [ yield project.Directory
      for source in project.Sources do
          if not (Project.isBundled source.Path) then
              let within = "src/" + source.Module.Substring(source.Module.IndexOf '/' + 1) + ".i"
              yield Path.GetFullPath source.Path[.. source.Path.Length - within.Length - 1] ]
    |> List.map Path.TrimEndingDirectorySeparator
    |> List.distinct

/// Adds the path of each source that changes to 'changes'.
let private observe (changes: BlockingCollection<string>) (directory: string) : IDisposable =
    let watcher = new FileSystemWatcher(directory, IncludeSubdirectories = true)
    let changed (path: string) =
        let inside = Path.GetRelativePath(directory, path).Replace('\\', '/')
        if inside = Project.FileName || inside.StartsWith "src/" && inside.EndsWith ".i" then changes.Add path
    watcher.Changed.Add(fun e -> changed e.FullPath)
    watcher.Created.Add(fun e -> changed e.FullPath)
    watcher.Deleted.Add(fun e -> changed e.FullPath)
    // Many editors write a new file, and then give it the name of the old one.
    watcher.Renamed.Add(fun e ->
        changed e.OldFullPath
        changed e.FullPath)
    watcher.EnableRaisingEvents <- true
    watcher

/// Runs a program in a directory until it ends, or until a source changes.
let private run (changes: BlockingCollection<string>) (directory: string) (program: string) (arguments: string list) =
    use child = nonNull (Process.Start(ProcessStartInfo("dotnet", program :: arguments, WorkingDirectory = directory)))
    while not (child.WaitForExit 20) && changes.Count = 0 do ()
    if not child.HasExited then
        child.Kill true
        child.WaitForExit()

/// Runs the tests, and again after each change, until the process is interrupted. 'load' reads the project, 'compile'
/// makes the image of its program, and 'guarded' shows an error of either.
let tests
    (configuration: Compiler.Configuration)
    (arguments: string list)
    (load: unit -> Project.Project)
    (compile: Project.Project -> byte[])
    (guarded: (unit -> int) -> int)
    : int =
    use changes = new BlockingCollection<string>()
    let output = "obj/test/bin"
    let mutable provided = None
    let mutable observed : (string * IDisposable) list = []
    let identity (project: Project.Project) = project.Name, project.References, project.Packages
    /// Builds the program, without MSBuild if that has nothing to provide.
    let build (project: Project.Project) =
        let withMSBuild () =
            provided <- None
            Build.build project configuration output
            |> Result.map (fun program ->
                provided <- Some { Project = identity project; Frameworks = Compiler.frameworks project.Sources }
                program)
        match provided with
        | Some known when known.Project = identity project ->
            let image = compile project
            let directory = Path.GetFullPath(output, project.Directory)
            if Compiler.writeGenerated directory image |> List.forall (fun name -> List.contains name known.Frameworks) then
                let program = Path.Combine(directory, project.Name + ".dll")
                File.WriteAllBytes(program, image)
                Ok program
            else withMSBuild ()
        | _ -> withMSBuild ()
    let once () =
        guarded (fun () ->
            let project = load ()
            let directories = packages project
            for directory, watcher in observed do
                if not (List.contains directory directories) then watcher.Dispose()
            observed <-
                [ for directory in directories ->
                      match List.tryFind (fst >> (=) directory) observed with
                      | Some known -> known
                      | None -> directory, observe changes directory ]
            match build project with
            | Ok program ->
                run changes project.Directory program arguments
                0
            | Error code -> code)
        |> ignore
    once ()
    // The first compilation in a process takes several times as long as the next ones, so it takes place while nobody waits.
    if changes.Count = 0 then
        try compile (load ()) |> ignore
        with _ -> ()
    while true do
        eprintfn "Waiting for a change."
        // An editor that saves several files, or one in several steps, causes one run.
        let changed = Collections.Generic.SortedSet<string>([ changes.Take() ], StringComparer.Ordinal)
        let mutable next = ""
        while changes.TryTake(&next, 50) do changed.Add next |> ignore
        eprintfn "\nChanged: %s" (String.Join(", ", changed |> Seq.map (fun path -> Path.GetRelativePath(".", path))))
        once ()
    0
