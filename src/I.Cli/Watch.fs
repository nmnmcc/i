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
          if not (Project.isBundled source.Path || Project.isCached source.Path) then yield Project.directoryOf source ]
    |> List.map Path.TrimEndingDirectorySeparator
    |> List.distinct

/// Adds the path of each source of a package that changes to 'changes', and that of each file for which 'isRead' is true.
/// A directory that is not that of a package is only looked at itself.
let private observe (changes: BlockingCollection<string>) (isRead: string -> bool) (directory: string, isPackage: bool) : IDisposable =
    let watcher = new FileSystemWatcher(directory, IncludeSubdirectories = isPackage)
    let changed (path: string) =
        let inside = Path.GetRelativePath(directory, path).Replace('\\', '/')
        let isLock = inside = Lock.FileName || inside = Build.NuGetLockName
        let isSource = inside = Project.FileName || isLock || inside.StartsWith "src/" && inside.EndsWith ".i"
        if isPackage && isSource || isRead path then changes.Add path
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
    use child = nonNull (Process.Start(ProcessStartInfo(DotNet.host, program :: arguments, WorkingDirectory = directory)))
    while not (child.WaitForExit 20) && changes.Count = 0 do ()
    if not child.HasExited then
        child.Kill true
        child.WaitForExit()

/// Runs the tests, and again after each change, until the process is interrupted. 'load' reads the project, 'compile'
/// makes the image of its program and passes on what that has read, and 'guarded' shows an error of either.
let tests
    (configuration: Compiler.Configuration)
    (arguments: string list)
    (load: unit -> Project.Project)
    (compile: (Reads.Read list -> unit) -> Project.Project -> byte[])
    (guarded: (unit -> int) -> int)
    : int =
    use changes = new BlockingCollection<string>()
    let output = "obj/test/bin"
    let mutable provided = None
    let mutable observed : ((string * bool) * IDisposable) list = []
    /// The paths that the program has read while it was compiled.
    let mutable read : Set<string> = Set.empty
    let note (reads: Reads.Read list) = read <- set [ for read in reads -> read.Path ]
    /// Whether a path, or the directory that has it, has been read.
    let isRead (path: string) = read.Contains path || read.Contains(string (Path.GetDirectoryName path))
    let identity (project: Project.Project) = project.Name, project.References, project.NuGet
    /// Builds the program, without MSBuild if that has nothing to provide.
    let build (project: Project.Project) =
        let withMSBuild () =
            provided <- None
            let built = Build.build project configuration output
            note (Build.reads project configuration)
            built
            |> Result.map (fun program ->
                provided <- Some { Project = identity project; Frameworks = Compiler.frameworks project.Sources }
                program)
        match provided with
        | Some known when known.Project = identity project ->
            let image = compile note project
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
            /// Sees to it that a change in one of the directories is noticed from now on.
            let look (directories: (string * bool) list) =
                for directory, watcher in observed do
                    if not (List.contains directory directories) then watcher.Dispose()
                observed <-
                    [ for directory in directories ->
                          match List.tryFind (fst >> (=) directory) observed with
                          | Some known -> known
                          | None -> directory, observe changes isRead directory ]
            let own = packages project
            /// Those of files outside the packages.
            let others () =
                [ for path in read do
                      let directory = string (Path.GetDirectoryName path)
                      let isInside (package: string) = path.StartsWith(package + string Path.DirectorySeparatorChar, StringComparison.Ordinal)
                      if not (List.exists isInside own) && Directory.Exists directory then yield directory ]
                |> List.distinct
            let directories () = [ for directory in own -> directory, true ] @ [ for directory in others () -> directory, false ]
            look (directories ())
            let built =
                try Build.alone project (fun () -> build project)
                finally look (directories ())
            match built with
            | Ok program ->
                run changes project.Directory program arguments
                0
            | Error code -> code)
        |> ignore
    once ()
    // The first compilation in a process takes several times as long as the next ones, so it takes place while nobody waits.
    if changes.Count = 0 then
        try compile ignore (load ()) |> ignore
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
