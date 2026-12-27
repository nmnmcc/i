// SPDX-License-Identifier: GPL-3.0-or-later

/// The programs whose files are open in an editor. A program is read from disk for each question, which takes about a
/// millisecond, and a session analyzes only the modules that have changed. So nothing here can be out of date.
module I.Cli.Workspace

open System
open System.Collections.Generic
open System.IO
open I.Compiler
open I.Compiler.Project

/// Lines and columns start at 1, as those of the compiler do.
/// How long the editor waits for one run of a macro, so that one that does not end does not stop it.
let patience = TimeSpan.FromSeconds 10.0

type Place = { Line: int; Column: int }

type Range = { Path: string; From: Place; To: Place }

type Edit = { Range: Range; Text: string }

/// A file, and the program that it is a part of. The program can lack the modules that the file does not need.
type View =
    { /// The directory of the project, or the file if it is a program of its own.
      Root: string
      Session: Compiler.Session
      Sources: Source list
      Program: Compiler.Program
      Unit: Compiler.Unit }

let rec private projectAbove (directory: string | null) : string option =
    match directory with
    | null -> None
    | d when File.Exists(Path.Combine(d, FileName)) -> Some d
    | d -> projectAbove (Path.GetDirectoryName d)

/// The directories below one that hold projects. What a build or a package manager writes is left out.
let rec private projectsBelow (directory: string) : string list =
    let skipped (path: string) =
        let name = string (Path.GetFileName path)
        name.StartsWith '.' || List.contains name [ "bin"; "obj"; "node_modules" ]
    [ if File.Exists(Path.Combine(directory, FileName)) then yield directory
      for below in Directory.GetDirectories directory do
          if not (skipped below) then yield! projectsBelow below ]

type Workspace() =
    let documents = Dictionary<string, string>(StringComparer.Ordinal)
    /// Each session with the file of each module that it knows.
    let sessions = List<struct (Compiler.Session * Dictionary<string, string>)>()

    let current (source: Source) =
        let path = Path.GetFullPath source.Path
        match documents.TryGetValue path with
        | true, text -> { source with Path = path; Text = text }
        | _ -> { source with Path = path }

    /// The packages that could not be restored, such as without a network. The editor is not kept waiting for them again.
    let missing = HashSet<(string * string) list>()

    /// How long an analysis waits for what runs while the program compiles.
    let mutable waiting = patience

    let load (directory: string) : Source list =
        // The editor does not wait for a fetch that hangs, as a build does.
        let project = Packages.loadWithin (TimeSpan.FromSeconds 60.0) true directory
        let restored () =
            if missing.Contains project.NuGet then project.References
            else
                match Build.restore project with
                | Ok references -> references
                | Error output ->
                    eprintf "%s" output
                    missing.Add project.NuGet |> ignore
                    project.References
        Build.references project |> Option.defaultWith restored |> List.iter Interop.addReference
        List.map current project.Sources

    /// The directory of the project of a file, or the file if it is a program of its own, and the sources of the program.
    let programOf (path: string) : string * Source list =
        let alone () = path, [ (if documents.ContainsKey path then current (script path "") else file path) ]
        match projectAbove (Path.GetDirectoryName path) with
        | Some directory ->
            let sources = load directory
            if sources |> List.exists (fun s -> s.Path = path) then directory, sources else alone ()
        | None -> alone ()

    /// The session that analyzes a program. Programs share one, and with it what is known about the library, unless two
    /// files have the same module path.
    let sessionFor (sources: Source list) : Compiler.Session =
        let modules = Compiler.withStandard sources |> List.filter (fun s -> s.Module <> "")
        let agrees (files: Dictionary<string, string>) =
            modules |> List.forall (fun s -> match files.TryGetValue s.Module with | true, path -> path = s.Path | _ -> true)
        let struct (session, files) =
            match sessions |> Seq.tryFind (fun struct (_, files) -> agrees files) with
            | Some found -> found
            | None ->
                let created = struct (Compiler.Session([], [], true), Dictionary<string, string>(StringComparer.Ordinal))
                sessions.Add created
                created
        for source in modules do files[source.Module] <- source.Path
        session

    let view (path: string) (whole: bool) (root: string, sources: Source list) : View option =
        let session = sessionFor sources
        let own = sources |> List.find (fun s -> s.Path = path)
        let program =
            if whole then session.Analyze(sources, waiting = waiting)
            else session.Analyze(sources, only = own.Module, waiting = waiting)
        program.Units
        |> List.tryFind (fun unit -> unit.Module.Module = own.Module)
        |> Option.map (fun unit -> { Root = root; Session = session; Sources = sources; Program = program; Unit = unit })

    /// How long an analysis waits for one run of a macro. Tests, which share a machine with other tests, wait longer.
    member _.Patience
        with get () = waiting
        and set value = waiting <- value

    /// The directories that the editor has open.
    member val Folders : string list = [] with get, set

    member _.Open(path: string, text: string) = documents[path] <- text
    member _.Close(path: string) = documents.Remove path |> ignore
    member _.IsOpen(path: string) = documents.ContainsKey path

    member _.Text(path: string) : string =
        match documents.TryGetValue path with
        | true, text -> text
        | _ -> File.ReadAllText path

    /// The programs that have open files: what each is known by, and its sources.
    member _.Programs : (string * Source list) list =
        [ for path in documents.Keys do
              match projectAbove (Path.GetDirectoryName path) with
              | Some directory ->
                  yield directory
                  // A file outside 'src' is a program of its own.
                  if not (path.StartsWith(Path.Combine(directory, "src") + string Path.DirectorySeparatorChar, StringComparison.Ordinal)) then
                      yield path
              | None -> yield path ]
        |> List.distinct
        |> List.map (fun root -> root, (if documents.ContainsKey root then snd (programOf root) else load root))

    member _.SessionFor(sources: Source list) : Compiler.Session = sessionFor sources

    /// A file with the modules that it needs.
    member _.View(path: string) : View option = view path false (programOf path)

    /// A file in every program of the workspace that it is a part of, each of them whole: a dependency is part of several.
    member x.Views(path: string) : View list =
        let own, sources = programOf path
        let others =
            [ for directory in List.collect projectsBelow x.Folders |> List.distinct do
                  if directory <> own && directory <> path then
                      // A project that cannot be read has no part in this. Its own files report why.
                      match (try Some(load directory) with CompileError _ -> None) with
                      | Some sources when sources |> List.exists (fun s -> s.Path = path) -> yield directory, sources
                      | _ -> () ]
        List.choose (view path true) ((own, sources) :: others)

    /// The sources of the projects of the workspace, without those of the packages that they depend on.
    member x.Own : Source list =
        [ for directory in List.collect projectsBelow x.Folders |> List.distinct do
              match (try load directory with CompileError _ -> []) with
              | [] -> ()
              | first :: _ as sources ->
                  let package = packageOf first.Module
                  yield! sources |> List.filter (fun s -> packageOf s.Module = package) ]

    /// Runs a step as if files had other texts.
    member _.With(texts: (string * string) list, step: unit -> 'a) : 'a =
        let before = List.ofSeq documents
        for path, text in texts do documents[path] <- text
        try step ()
        finally
            documents.Clear()
            for pair in before do documents[pair.Key] <- pair.Value
