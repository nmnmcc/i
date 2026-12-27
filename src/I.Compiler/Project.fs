// SPDX-License-Identifier: GPL-3.0-or-later

/// A project is a directory with an 'i.toml' file. Its sources are the '.i' files under 'src'. The packages that come
/// with the toolchain, such as 'std', are projects like any other.
module I.Compiler.Project

open System
open System.IO
open System.Text
open System.Text.RegularExpressions
open NuGet.Versioning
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
      /// Assemblies that are listed under 'references'.
      References: string list
      /// NuGet packages and their versions, from this package and its dependencies, each once.
      Packages: (string * string) list }

[<Literal>]
let FileName = "i.toml"

let private error path (message: string) : 'a =
    raise (CompileError("3.13", $"{path}: {message}", None))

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

/// One version of each NuGet package that the packages of a program ask for, as (package of i, NuGet package, version),
/// in the order in which they are first asked for. NuGet names a package without regard to case. Where the requests name
/// a lowest version, the highest of these is used, as NuGet does for the packages that NuGet packages depend on. Other
/// requests, such as for a range, must be the same, because a program can use only one version.
let private unified (path: string) (wanted: (string * string * string) list) : (string * string) list =
    [ for _, requests in wanted |> List.groupBy (fun (_, id: string, _) -> id.ToLowerInvariant()) do
          let _, id, first = requests.Head
          let lowest =
              requests
              |> List.map (fun (_, _, version) ->
                  let mutable parsed: NuGetVersion | null = null
                  if NuGetVersion.TryParse(version, &parsed) then Some(nonNull parsed, version) else None)
          if List.forall Option.isSome lowest then
              yield id, lowest |> List.map Option.get |> List.maxBy fst |> snd
          elif requests |> List.forall (fun (_, _, version) -> version = first) then yield id, first
          else
              let asked = [ for package, _, version in requests -> $"'{package}' asks for '{version}'" ] |> String.concat ", "
              error path $"The packages ask for versions of the NuGet package '{id}' that cannot be one: {asked}." ]

/// Loads a project, with its tests or without them, and, transitively, the projects that it depends on. Every package
/// depends on 'std' [3.14].
let load (tests: bool) (directory: string) : Project =
    let loaded = Collections.Generic.Dictionary<string, string>()
    let sources = Collections.Generic.List<Source>()
    let references = Collections.Generic.List<string>()
    let packages = Collections.Generic.List<string * string * string>()
    let rec visit (directory: string) (expected: string option) =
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
            let dependencies =
                [ for key, value in table path "dependencies" toml do
                      match value with
                      | :? TomlTable as t when t.Count = 1 && t.ContainsKey "path" ->
                          yield key, Path.Combine(directory, text path "'path'" t["path"])
                      | :? TomlTable as t when t.Count = 1 && isTrue "toolchain" t ->
                          if not (Directory.Exists(bundled key)) then
                              error path $"The toolchain has no package '{key}'."
                          yield key, bundled key
                      | _ ->
                          error path $"The dependency '{key}' must have the form {{ path = \"...\" }} or {{ toolchain = true }}." ]
            let root = Path.Combine(directory, "src")
            if not (Directory.Exists root) then error path "The project has no 'src' directory."
            let files = Directory.GetFiles(root, "*.i", SearchOption.AllDirectories)
            if files.Length = 0 then error path "The 'src' directory has no '.i' files."
            for found in files |> Array.sortWith (fun a b -> String.CompareOrdinal(a, b)) do
                let relative = Path.GetRelativePath(root, found).Replace('\\', '/')
                let modulePath = $"{name}/{relative.Substring(0, relative.Length - 2)}"
                // The tests of a dependency are its own business.
                if not (isTest modulePath) || tests && expected.IsNone then
                    sources.Add
                        { file found with
                            Module = modulePath
                            Packages = name :: List.map fst dependencies }
            match toml.TryGetValue "references" with
            | true, (:? TomlTable as t) ->
                match t.TryGetValue "assemblies" with
                | true, (:? TomlArray as a) ->
                    for item in a do
                        references.Add(Path.Combine(directory, text path "An assembly" (nonNull item)))
                | _ -> error path "'references' must have an 'assemblies' array."
            | _ -> ()
            for package, version in table path "packages" toml do
                packages.Add((name, package, text path $"The version of '{package}'" version))
            for key, location in dependencies do visit location (Some key)
            if name <> "std" then visit (bundled "std") (Some "std")
    visit directory None
    let root = Path.GetFullPath directory
    { Name = (loaded |> Seq.find (fun p -> p.Value = root)).Key
      Directory = root
      Sources = List.ofSeq sources
      Tests = tests
      References = List.ofSeq references
      Packages = unified (Path.Combine(root, FileName)) (List.ofSeq packages) }
