// SPDX-License-Identifier: GPL-3.0-or-later

/// A project is a directory with an 'i.toml' file. Its sources are the '.i' files under 'src'.
module I.Compiler.Project

open System
open System.IO
open System.Text.RegularExpressions
open Tomlyn
open Tomlyn.Model

type Project =
    { Name: string
      Directory: string
      /// The modules of this package first, then those of its dependencies.
      Sources: Compiler.Source list
      /// Assemblies that are listed under 'references'.
      References: string list
      /// NuGet packages and their versions, from this package and its dependencies.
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

/// Loads a project and, transitively, the projects that it depends on by path.
let load (directory: string) : Project =
    let loaded = Collections.Generic.Dictionary<string, string>()
    let sources = Collections.Generic.List<Compiler.Source>()
    let references = Collections.Generic.List<string>()
    let packages = Collections.Generic.List<string * string>()
    let rec visit (directory: string) (expected: string option) =
        let directory = Path.GetFullPath directory
        let path, toml = read directory
        let name =
            match toml.TryGetValue "name" with
            | true, value -> text path "'name'" value
            | _ -> error path "'name' is required."
        if not (Regex.IsMatch(name, "^[a-z][A-Za-z0-9_]*$")) then
            error path $"'{name}' is not a valid package name. A name starts with a lowercase letter."
        if name = "std" then error path "The name 'std' is that of the standard library."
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
                      | :? TomlTable as t when t.ContainsKey "path" ->
                          yield key, Path.Combine(directory, text path "'path'" t["path"])
                      | _ -> error path $"The dependency '{key}' must have the form {{ path = \"...\" }}." ]
            let root = Path.Combine(directory, "src")
            if not (Directory.Exists root) then error path "The project has no 'src' directory."
            let files = Directory.GetFiles(root, "*.i", SearchOption.AllDirectories)
            if files.Length = 0 then error path "The 'src' directory has no '.i' files."
            for file in files |> Array.sortWith (fun a b -> String.CompareOrdinal(a, b)) do
                let relative = Path.GetRelativePath(root, file).Replace('\\', '/')
                sources.Add
                    { Compiler.load file with
                        Module = $"{name}/{relative.Substring(0, relative.Length - 2)}"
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
                packages.Add((package, text path $"The version of '{package}'" version))
            for key, location in dependencies do visit location (Some key)
    visit directory None
    let root = Path.GetFullPath directory
    { Name = (loaded |> Seq.find (fun p -> p.Value = root)).Key
      Directory = root
      Sources = List.ofSeq sources
      References = List.ofSeq references
      Packages = packages |> Seq.distinct |> List.ofSeq }
