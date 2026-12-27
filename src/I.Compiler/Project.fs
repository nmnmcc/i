// SPDX-License-Identifier: GPL-3.0-or-later

/// A project is a directory with an 'i.toml' file. Its sources are the '.i' files under 'src'. The packages that come
/// with the toolchain, such as 'std', and those from git repositories, which lie in the cache, are projects like any
/// other.
module I.Compiler.Project

open System
open System.IO
open System.Text
open System.Text.RegularExpressions
open Tomlyn
open Tomlyn.Model

/// The text of a module, and where it belongs.
type Source =
    { Path: string
      Text: string
      /// The module path [3.13], or an empty string for a file that is a whole program.
      Module: string
      /// The packages whose modules this file can import.
      Packages: string list }

/// A file that is a whole program.
let script (path: string) (text: string) =
    { Path = path; Text = text; Module = ""; Packages = [] }

/// Reads a source file, which must be valid UTF-8 [3.1].
let file (path: string) : Source =
    let encoding = UTF8Encoding(encoderShouldEmitUTF8Identifier = false, throwOnInvalidBytes = true)
    let bytes = File.ReadAllBytes path
    try
        let start = if bytes.Length >= 3 && bytes[0] = 0xEFuy && bytes[1] = 0xBBuy && bytes[2] = 0xBFuy then 3 else 0
        script path (encoding.GetString(bytes, start, bytes.Length - start))
    with :? DecoderFallbackException ->
        raise (CompileError("3.1", $"'{path}' is not valid UTF-8.", None))

/// The package of a module path.
let packageOf (path: string) =
    if path = "" then "" else path.Substring(0, path.IndexOf '/')

/// Whether a module holds tests of its package [5.7]. 'i test', 'i check', and the language server read these modules.
let isTest (path: string) = path.EndsWith("_test", StringComparison.Ordinal)

/// The directory of a package that comes with the toolchain. These lie beside the compiler.
let bundled (name: string) =
    let compiler = Reflection.Assembly.GetExecutingAssembly().Location
    let directory = if compiler = "" then AppContext.BaseDirectory else string (Path.GetDirectoryName compiler)
    Path.Combine(directory, "pkgs", name)

/// Whether a file is of a package of the toolchain. A runtime error names no places in these, so that the places are
/// those of the program.
let isBundled (path: string) =
    Path.GetFullPath(path).StartsWith(Path.GetFullPath(bundled "std" |> Path.GetDirectoryName |> string) + string Path.DirectorySeparatorChar, StringComparison.Ordinal)

/// Whether a file is of a package of a git repository, which lies in the cache that all programs share. Nothing changes
/// it there.
let isCached (path: string) =
    Path.GetFullPath(path).StartsWith(Lock.cache () + string Path.DirectorySeparatorChar, StringComparison.Ordinal)

/// The directory of the package of a source, or that of the file if it is a whole program.
let directoryOf (source: Source) : string =
    let above (path: string) = match Path.GetDirectoryName path with | null | "" -> path | directory -> directory
    // 'app/shapes/round' is the file 'src/shapes/round.i' of its package.
    let depth = 1 + (source.Module |> Seq.filter ((=) '/') |> Seq.length)
    Seq.fold (fun path _ -> above path) (Path.GetFullPath source.Path) (seq { 1 .. depth })

type Project =
    { Name: string
      Directory: string
      /// The modules of this package first, then those of its dependencies.
      Sources: Source list
      /// The sources include the tests of this package [5.7].
      Tests: bool
      /// The assemblies that are dependencies of this package and of its dependencies.
      References: string list
      /// The NuGet packages of this package and of its dependencies, each once, with the ranges as NuGet writes them.
      NuGet: (string * string) list }

[<Literal>]
let FileName = "i.toml"

let private error (path: string) (message: string) : 'a = Lock.fail path message

let private read (directory: string) =
    let path = Path.Combine(directory, FileName)
    if not (File.Exists path) then error path "The project file was not found."
    try path, nonNull (TomlSerializer.Deserialize<TomlTable>(File.ReadAllText path))
    with :? TomlException as e -> error path e.Message

let private table (path: string) (key: string) (parent: TomlTable) : (string * obj) list =
    match parent.TryGetValue key with
    | true, (:? TomlTable as t) -> [ for pair in t -> pair.Key, pair.Value ]
    | true, _ -> error path $"'{key}' must be a table."
    | _ -> []

let private text (path: string) (what: string) (value: obj) =
    match value with
    | :? string as s -> s
    | _ -> error path $"{what} must be a string."

let private isTrue (key: string) (table: TomlTable) =
    match table.TryGetValue key with
    | true, (:? bool as given) -> given
    | _ -> false

/// What a manifest says about a dependency of a package.
type private Dependency =
    /// The path of a directory, relative to that of the package.
    | Local of string
    | Toolchain
    | Repository of Lock.Origin
    /// A NuGet package, in a range of versions as written and as read.
    | NuGet of written: string * range: Versions.Range
    /// The path of a .NET assembly, relative to that of the package.
    | Assembly of string

let private keysOfDependencies = set [ "path"; "toolchain"; "git"; "directory"; "version"; "commit"; "assembly" ]

/// A dependency of a table such as '[dependencies]' or '[overrides]'.
let private dependency (path: string) (name: string) (value: obj) : Dependency =
    let invalid () =
        error path
            $"""The dependency '{name}' must be a version of a NuGet package, such as "^1.0.0", or have the form {{ path = "..." }}, {{ toolchain = true }}, {{ git = "...", version = "..." }}, {{ git = "...", commit = "..." }}, or {{ assembly = "..." }}."""
    let range (written: string) =
        match Versions.parse written with
        | Some range -> written, range
        | None -> error path $"'{written}' is not a range of versions, such as '^1.2.0'."
    match value with
    | :? string as written ->
        if not (Regex.IsMatch(name, "^[A-Za-z0-9_][A-Za-z0-9_.-]*$")) then
            error path $"'{name}' is not the name of a NuGet package."
        let written, parsed = range written
        if parsed.Length <> 1 then error path $"NuGet cannot take '{written}': a range for a NuGet package has no '||'."
        NuGet(written, parsed)
    | :? TomlTable as t ->
        // TOML reads 'Newtonsoft.Json = "..."' as a table 'Newtonsoft', which has 'Json'.
        if t.Count > 0 && not (t.Keys |> Seq.exists keysOfDependencies.Contains) then
            error path $"""'{name}' is not a dependency. A name with '.' stands in quotes, as in "Newtonsoft.Json" = "^13.0.0"."""
        let keys = set t.Keys
        let value (key: string) = text path $"'{key}' of '{name}'" t[key]
        if keys = set [ "path" ] then Local(value "path")
        elif keys = set [ "toolchain" ] && isTrue "toolchain" t then Toolchain
        elif keys = set [ "assembly" ] then Assembly(value "assembly")
        elif keys.Contains "git" && Set.isSubset keys (set [ "git"; "directory"; "version"; "commit" ])
             && keys.Contains "version" <> keys.Contains "commit" then
            let url = value "git"
            if not (Lock.isAddress url) then
                error path $"'{url}' is not the address of a git repository, such as 'https://host/path'."
            let directory =
                if not (keys.Contains "directory") then ""
                else
                    match Lock.within "" (value "directory") with
                    | Some found when found <> "" -> found
                    | _ -> error path $"The 'directory' of '{name}' is not a directory of the repository."
            let version = if keys.Contains "version" then Some(range (value "version")) else None
            let commit =
                if not (keys.Contains "commit") then None
                else
                    let written = value "commit"
                    if not (Lock.isCommit written) then error path $"A commit is its full hash, which '{written}' is not."
                    Some written
            Repository { Url = url; Directory = directory; Version = version; Commit = commit }
        else invalid ()
    | _ -> invalid ()

/// One range of each NuGet package that the packages of a program ask for, as (package of i, NuGet package, range), in
/// the order in which they are first asked for. NuGet names a package without regard to case. A program has one version
/// of each package, so the range takes what all of them take. NuGet then takes its lowest version.
let private unified (path: string) (wanted: (string * string * (string * Versions.Range)) list) : (string * string) list =
    [ for _, requests in wanted |> List.groupBy (fun (_, id: string, _) -> id.ToLowerInvariant()) do
          let _, id, _ = requests.Head
          let shared = requests |> List.map (fun (_, _, (_, range)) -> range.Head) |> List.reduce Versions.intersect
          if Versions.isEmpty shared then
              let asked = [ for package, _, (written, _) in requests -> $"'{package}' asks for '{written}'" ] |> String.concat ", "
              error path $"No version of the NuGet package '{id}' is in every range: {asked}. Choose one in [overrides]."
          yield id, Versions.toNuGet shared ]

/// Loads a project and what it depends on. Without 'complete', the project itself need not have sources yet.
let private loading (complete: bool) (cache: string) (tests: bool) (directory: string) : Project =
    let loaded = Collections.Generic.Dictionary<string, string>()
    let sources = Collections.Generic.List<Source>()
    let assemblies = Collections.Generic.List<string>()
    let nuget = Collections.Generic.List<string * string * (string * Versions.Range)>()
    let root = Path.GetFullPath directory
    let lockPath = Path.Combine(root, Lock.FileName)
    let locked = lazy (Lock.read root |> List.map (fun entry -> entry.Name, entry) |> dict)
    // What the program takes instead of what its packages ask for.
    let overrides =
        lazy
            (let path, toml = read root
             [ for key, value in table path "overrides" toml -> key, dependency path key value ])
    let overridden (key: string) (asked: Dependency) =
        overrides.Force()
        |> List.tryPick (fun (name, replaced) ->
            let same =
                match asked, replaced with
                | NuGet _, NuGet _ -> String.Equals(name, key, StringComparison.OrdinalIgnoreCase)
                | _ -> name = key
            if same then Some replaced else None)
    /// 'within' is the directory in the cache of the package of a repository that this one is a part of.
    let rec visit (directory: string) (expected: string option) (within: string option) =
        let directory = Path.GetFullPath directory
        let path, toml = read directory
        let name =
            match toml.TryGetValue "name" with
            | true, value -> text path "'name'" value
            | _ -> error path "'name' is required."
        if not (Regex.IsMatch(name, "^[a-z][A-Za-z0-9_]*$")) then
            error path $"'{name}' is not a valid package name. A name starts with a lowercase letter."
        if name = "std" && expected.IsSome && directory <> Path.GetFullPath(bundled "std") then
            error path "The name 'std' is that of the standard library."
        match expected with
        | Some e when e <> name -> error path $"The package is named '{name}', but the dependency is named '{e}'."
        | _ -> ()
        match loaded.TryGetValue name with
        | true, other when other <> directory -> error path $"Two packages are named '{name}'."
        | true, _ -> ()
        | _ ->
            loaded[name] <- directory
            for old in [ "packages"; "references" ] do
                if toml.ContainsKey old then
                    error path $"""'[{old}]' is not read. List it under [dependencies], as in "Newtonsoft.Json" = "^13.0.0" or Library = {{ assembly = "lib/Library.dll" }}."""
            let dependencies = [ for key, value in table path "dependencies" toml -> key, dependency path key value ]
            // The packages of i that a module of this one can import.
            let imported =
                dependencies
                |> List.choose (fun (key, asked) ->
                    match asked with
                    | Local _ | Toolchain | Repository _ -> Some key
                    | NuGet _ | Assembly _ -> None)
            let src = Path.Combine(directory, "src")
            let needed = complete || expected.IsSome
            if needed && not (Directory.Exists src) then error path "The project has no 'src' directory."
            let files = if Directory.Exists src then Directory.GetFiles(src, "*.i", SearchOption.AllDirectories) else [||]
            if needed && files.Length = 0 then error path "The 'src' directory has no '.i' files."
            for found in files |> Array.sortWith (fun a b -> String.CompareOrdinal(a, b)) do
                let relative = Path.GetRelativePath(src, found).Replace('\\', '/')
                let modulePath = $"{name}/{relative.Substring(0, relative.Length - 2)}"
                // The tests of a dependency are its own business.
                if not (isTest modulePath) || tests && expected.IsNone then
                    sources.Add
                        { file found with
                            Module = modulePath
                            Packages = name :: imported }
            // What a package asks of NuGet and of assemblies itself comes before what its dependencies ask.
            let own, others =
                dependencies
                |> List.partition (fun (_, asked) ->
                    match asked with
                    | NuGet _ | Assembly _ -> true
                    | _ -> false)
            for key, asked in own @ others do
                match overridden key asked with
                | Some replaced -> follow (Path.Combine(root, FileName)) key replaced name root None
                | None -> follow path key asked name directory within
            if name <> "std" then visit (bundled "std") (Some "std") None
    /// Follows a dependency of the package 'who' in 'directory', which the manifest 'path' names.
    and follow (path: string) (key: string) (asked: Dependency) (who: string) (directory: string) (within: string option) =
        match asked with
        | NuGet(written, range) -> nuget.Add((who, key, (written, range)))
        | Assembly file ->
            let target = Path.GetFullPath(Path.Combine(directory, file))
            match within with
            | Some cached when not (target.StartsWith(cached + string Path.DirectorySeparatorChar, StringComparison.Ordinal)) ->
                error path $"The assembly '{key}' is outside its package, and a repository gives only that."
            | _ -> assemblies.Add target
        | Toolchain ->
            if not (Directory.Exists(bundled key)) then error path $"The toolchain has no package '{key}'."
            visit (bundled key) (Some key) None
        | Local relative ->
            let target = Path.GetFullPath(Path.Combine(directory, relative))
            match within with
            | Some cached when not (target.StartsWith(cached + string Path.DirectorySeparatorChar, StringComparison.Ordinal)) ->
                error path $"The dependency '{key}' leads out of its package, and a repository gives only that."
            | _ -> visit target (Some key) within
        | Repository asked -> repository key asked who
    /// Visits a package of a git repository that 'who' asks for, at what the lock records.
    and repository (key: string) (asked: Lock.Origin) (who: string) =
        let relock (message: string) = error lockPath $"{message} Run 'i lock'."
        match locked.Force().TryGetValue key with
        | false, _ -> relock $"'{who}' takes '{key}' from {asked.Url}, which {Lock.FileName} does not record."
        | true, entry ->
            if not (Lock.sameRepository asked.Url entry.Url && asked.Directory = entry.Directory) then
                let from url (directory: string) = if directory = "" then url else $"{url} ({directory})"
                relock $"'{who}' takes '{key}' from {from asked.Url asked.Directory}, and {Lock.FileName} from {from entry.Url entry.Directory}."
            if not (Lock.satisfies asked entry) then
                relock $"'{who}' asks for {key} {Lock.wanted asked}, and {Lock.FileName} has {Lock.found entry}."
            let cached = Path.GetFullPath(Lock.directoryOf cache entry)
            if not (Directory.Exists cached) then raise (Lock.NotFetched key)
            visit cached (Some key) (Some cached)
    visit root None None
    { Name = (loaded |> Seq.find (fun p -> p.Value = root)).Key
      Directory = root
      Sources = List.ofSeq sources
      Tests = tests
      References = List.ofSeq assemblies
      NuGet = unified (Path.Combine(root, FileName)) (List.ofSeq nuget) }

/// Loads a project, with its tests or without them, and, transitively, the projects that it depends on. Every package
/// depends on 'std' [3.14]. A package from a git repository lies in the cache, where 'i.lock' says which.
let loadFrom (cache: string) (tests: bool) (directory: string) : Project = loading true cache tests directory

/// Loads a project with the cache that all programs share.
let load (tests: bool) (directory: string) : Project = loadFrom (Lock.cache ()) tests directory

/// What a project depends on, which its NuGet packages can be restored for before it has sources of its own.
let dependencies (directory: string) : Project = loading false (Lock.cache ()) false directory
