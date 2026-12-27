// SPDX-License-Identifier: GPL-3.0-or-later

/// A project takes packages of git repositories from the cache, as 'i.lock' records them.
module I.Tests.PackageTests

open System
open System.IO
open Xunit
open I.Compiler

/// A temporary directory with files, which is removed afterward.
let private files (body: (string -> string -> unit) -> string -> unit) =
    let directory = Directory.CreateTempSubdirectory "i-packages-"
    try
        let write (name: string) (text: string) =
            let path = Path.Combine(directory.FullName, name)
            Directory.CreateDirectory(string (Path.GetDirectoryName path)) |> ignore
            File.WriteAllText(path, text)
        body write directory.FullName
    finally directory.Delete true

let private commit = String.replicate 40 "a"

let private hash (letter: string) = "sha256:" + String.replicate 64 letter

/// An entry of 'i.lock'.
let private locked (name: string) (extra: string) (hashed: string) =
    $"\n[[package]]\nname = \"{name}\"\ngit = \"https://example.com/{name}\"\n{extra}commit = \"{commit}\"\nhash = \"{hash hashed}\"\n"

let private failsWith (expected: string) (load: unit -> Project.Project) =
    let message =
        try
            load () |> ignore
            "no error"
        with CompileError(_, message, _) -> message
    Assert.Contains(expected, message)

[<Fact>]
let ``A project takes packages of git repositories from the cache`` () =
    files (fun write root ->
        let cache = Path.Combine(root, "cache")
        let load () = Project.loadFrom cache false (Path.Combine(root, "app"))
        let manifest (colors: string) =
            write "app/i.toml" $"name = \"app\"\n\n[dependencies]\ncolors = {{ git = \"https://example.com/colors\", {colors} }}\n"
        let digits = String.replicate 64 "1"
        let cached (name: string) (text: string) = write $"cache/colors-{digits}/{name}" text
        write "app/src/main.i" "main = () { }\n"
        manifest "version = \"^1.2.0\""
        write "app/i.lock" ("version = 1\n" + locked "colors" "version = \"1.3.0\"\n" "1")
        Assert.Throws<Lock.NotFetched>(fun () -> load () |> ignore) |> ignore
        // A package of a repository can depend on packages in its directory, which are a part of it.
        cached "i.toml" "name = \"colors\"\n\n[dependencies]\nshades = { path = \"shades\" }\n"
        cached "src/colors.i" "one = 1\n"
        cached "shades/i.toml" "name = \"shades\"\n"
        cached "shades/src/shades.i" "one = 1\n"
        // 'Assert.Equal<string>' here would make F# read the explicit type arguments of other files differently.
        let modules () = [| for source in (load ()).Sources do if not (source.Module.StartsWith "std/") then yield source.Module |]
        Assert.Equal<string array>([| "app/main"; "colors/colors"; "shades/shades" |], modules ())

        // The locked version must be in the range that a manifest asks for.
        manifest "version = \"^1.4.0\""
        failsWith "'app' asks for colors ^1.4.0, and i.lock has 1.3.0. Run 'i lock'." load
        manifest "version = \"~1.2.0\""
        failsWith "'app' asks for colors ~1.2.0, and i.lock has 1.3.0." load
        let other = String.replicate 40 "b"
        manifest $"commit = \"{other}\""
        failsWith "'app' asks for colors commit bbbbbbbbbbbb, and i.lock has 1.3.0." load
        manifest $"commit = \"{commit}\""
        Assert.Equal<string array>([| "app/main"; "colors/colors"; "shades/shades" |], modules ())

        // A package that the lock does not have, or has from elsewhere, needs a new lock.
        write "app/i.toml" "name = \"app\"\n\n[dependencies]\nshapes = { git = \"https://example.com/shapes\", version = \"^1.0.0\" }\n"
        failsWith "'app' takes 'shapes' from https://example.com/shapes, which i.lock does not record." load
        write "app/i.toml" "name = \"app\"\n\n[dependencies]\ncolors = { git = \"https://example.org/colors\", version = \"^1.0.0\" }\n"
        failsWith "'app' takes 'colors' from https://example.org/colors, and i.lock from https://example.com/colors." load

        // What the program names instead of a dependency takes its place, also for the packages that it depends on.
        write "app/i.toml" (
            "name = \"app\"\n\n[dependencies]\ncolors = { git = \"https://example.com/colors\", version = \"^1.2.0\" }\n"
            + "\n[overrides]\nshades = { path = \"../own\" }\n")
        write "own/i.toml" "name = \"shades\"\n"
        write "own/src/own.i" "one = 1\n"
        Assert.Equal<string array>([| "app/main"; "colors/colors"; "shades/own" |], modules ())

        // A package of a repository cannot reach outside its directory.
        cached "i.toml" "name = \"colors\"\n\n[dependencies]\nshades = { path = \"../shades\" }\n"
        write "app/i.toml" "name = \"app\"\n\n[dependencies]\ncolors = { git = \"https://example.com/colors\", version = \"^1.2.0\" }\n"
        failsWith "The dependency 'shades' leads out of its package" load)

[<Fact>]
let ``A program takes one version of each NuGet package, in every range that asks for it`` () =
    files (fun write root ->
        let package (name: string) (manifest: string) =
            write $"{name}/i.toml" $"name = \"{name}\"\n\n[dependencies]\n{manifest}"
            write $"{name}/src/{name}.i" "one = 1\n"
        let app (rest: string) =
            package "app" (
                "old = { path = \"../old\" }\nnew = { path = \"../new\" }\n"
                + "\"Some.Library\" = \"^10.0.0-rc.2\"\nOther = \"2.0.0\"\n" + rest)
        app ""
        package "old" "\"some.library\" = \">=9.0.0\"\nOther = \"2.0.0\"\n"
        package "new" "\"Some.Library\" = \"^10.0.0\"\n"
        let load () = Project.loadFrom (Path.Combine(root, "cache")) false (Path.Combine(root, "app"))
        Assert.Equal<(string * string) array>(
            [| "Some.Library", "[10.0.0,11.0.0)"; "Other", "[2.0.0]" |], Array.ofList (load ()).NuGet)
        package "new" "Other = \"3.0.0\"\n"
        failsWith "is in every range: 'app' asks for '2.0.0', 'old' asks for '2.0.0', 'new' asks for '3.0.0'." load
        app "\n[overrides]\nOther = \"3.1.0\"\n"
        Assert.Equal<(string * string) array>(
            [| "Some.Library", "[10.0.0-rc.2,11.0.0)"; "Other", "[3.1.0]" |], Array.ofList (load ()).NuGet))

[<Fact>]
let ``A manifest names a repository, and a range or a commit`` () =
    files (fun write root ->
        let load () = Project.loadFrom (Path.Combine(root, "cache")) false root
        write "src/main.i" "main = () { }\n"
        let dependency (value: string) = write "i.toml" $"name = \"app\"\n\n[dependencies]\ncolors = {value}\n"
        for value, message in
            [ "{ git = \"https://example.com/colors\" }", "The dependency 'colors' must be a version"
              $"{{ git = \"https://example.com/c\", version = \"1.0.0\", commit = \"{commit}\" }}", "must be a version"
              "{ git = \"../colors\", version = \"1.0.0\" }", "'../colors' is not the address of a git repository"
              "{ git = \"git@-oProxyCommand=x:c\", version = \"1.0.0\" }", "is not the address of a git repository"
              "{ git = \"https://example.com/c\", version = \"latest\" }", "'latest' is not a range of versions"
              "{ git = \"https://example.com/c\", commit = \"abc123\" }", "A commit is its full hash"
              "{ git = \"https://example.com/c\", version = \"1.0.0\", directory = \"../up\" }", "is not a directory of the repository"
              "\"1.x || 2.x\"", "NuGet cannot take '1.x || 2.x'"
              "{ git = \"git@example.com:c.git\", version = \"1.0.0\" }", "which i.lock does not record" ] do
            dependency value
            failsWith message load
        write "i.toml" "name = \"app\"\n\n[dependencies]\nNewtonsoft.Json = \"^13.0.0\"\n"
        failsWith "A name with '.' stands in quotes" load
        write "i.toml" "name = \"app\"\n\n[references]\nassemblies = []\n"
        failsWith "'[references]' is not read. List it under [dependencies]" load)

[<Fact>]
let ``Ranges take the versions that npm takes`` () =
    let failures =
        [ for line in File.ReadAllLines(Support.pathOf "tests/ranges.txt") do
              if line <> "" && not (line.StartsWith '#') then
                  match line.Split '\t' with
                  | [| range; "invalid" |] -> if (Versions.parse range).IsSome then yield line
                  | [| range; version; expected |] ->
                      match Versions.parse range, Versions.tryVersion version with
                      | Some parsed, Some found -> if Versions.matches parsed found <> (expected = "yes") then yield line
                      | _ -> yield line
                  | _ -> yield line ]
    Assert.Empty failures
