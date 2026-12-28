// SPDX-License-Identifier: GPL-3.0-or-later

/// A project takes packages of git repositories from the cache, as 'i.lock' records them.
module I.Tests.PackageTests

open System
open System.IO
open System.IO.Compression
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
        failsWith "The dependency 'shades' leads out of its package" load
        cached "i.toml" "name = \"colors\"\n\n[dependencies]\nOutside = { assembly = \"../../outside.dll\" }\n"
        failsWith "The assembly 'Outside' is outside its package" load)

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

/// Runs a program to its end, and returns its status and what it wrote.
let private run (directory: string) (program: string) (arguments: string list) (variables: (string * string) list) =
    let start = Diagnostics.ProcessStartInfo(program, arguments, RedirectStandardOutput = true, RedirectStandardError = true)
    start.WorkingDirectory <- directory
    for name, value in variables do start.Environment[name] <- value
    let result = Diagnostics.Process.RunAndCaptureText(start, TimeSpan.FromMinutes 2.0)
    Assert.False(result.ExitStatus.Canceled, $"'{program}' did not end within two minutes.")
    result.ExitStatus.ExitCode, result.StandardOutput, result.StandardError

/// Git repositories that a test makes in a temporary directory, and the command line that uses them.
type private Repositories =
    { Root: string
      Write: string -> string -> unit
      /// Runs git in a repository.
      Git: string -> string list -> unit
      /// Commits all that a repository has, and tags the commit.
      Release: string -> string -> unit
      /// A dependency of a manifest on a repository, at a range.
      Taken: string -> string -> string
      /// Runs 'i' with these variables, and the root of the test as the current directory.
      I: (string * string) list -> string list -> int * string * string }

/// Makes repositories of these names, each with a manifest, and lets 'body' use them.
let private repositories (names: string list) (body: Repositories -> unit) =
    files (fun write root ->
        let git (repository: string) (arguments: string list) =
            // No setting of the user's git changes what the repositories of the test hold.
            let settings =
                [ "user.name=test"; "user.email=test@example.com"; "commit.gpgsign=false"; "tag.gpgsign=false"
                  "core.hooksPath=/dev/null"; "core.autocrlf=false" ]
            let code, _, errors =
                run root "git" ([ "-C"; Path.Combine(root, repository) ] @ List.collect (fun s -> [ "-c"; s ]) settings @ arguments) []
            Assert.True((code = 0), errors)
        let release (repository: string) (tag: string) =
            git repository [ "add"; "-A" ]
            git repository [ "commit"; "-q"; "--allow-empty"; "-m"; tag ]
            git repository [ "tag"; "-f"; tag ]
        for name in names do
            write $"{name}/i.toml" $"name = \"{name}\"\n"
            git name [ "init"; "-q" ]
        let taken (name: string) (range: string) =
            let at = Uri(Path.Combine(root, name)).AbsoluteUri
            $"{name} = {{ git = \"{at}\", version = \"{range}\" }}\n"
        let i (variables: (string * string) list) (arguments: string list) =
            run root "dotnet" (Path.Combine(AppContext.BaseDirectory, "i.dll") :: arguments) variables
        body { Root = root; Write = write; Git = git; Release = release; Taken = taken; I = i }
        // Windows removes no read-only file, such as those of the cache and of git.
        for file in Directory.EnumerateFiles(root, "*", SearchOption.AllDirectories) do
            File.SetAttributes(file, FileAttributes.Normal))

/// Removes the cache, whose files are read-only.
let private empty (cache: string) =
    for file in Directory.EnumerateFiles(cache, "*", SearchOption.AllDirectories) do
        File.SetAttributes(file, FileAttributes.Normal)
    Directory.Delete(cache, true)

/// The package manager is a program of the toolchain, so this is its test as much as that of loading: a program takes
/// packages from git repositories that are made here.
[<Fact>]
let ``A program takes packages from git repositories`` () =
    repositories [ "shades"; "colors" ] (fun made ->
        let write = made.Write
        let cache = Path.Combine(made.Root, "cache")
        let iWith (variables: (string * string) list) (command: string) =
            made.I (("I_PACKAGES", cache) :: variables) [ command; "app" ]
        let i = iWith []
        let shade (version: string) =
            write "shades/src/shades.i" $"(\n\tshade,\n)\n\nshade = () {{ \"light {version}\" }}\n"
            made.Release "shades" $"v{version}.0"
        shade "1.0"
        shade "1.1"
        write "colors/i.toml" ("name = \"colors\"\n\n[dependencies]\n" + made.Taken "shades" "^1.0.0")
        write "colors/src/colors.i" "(\n\tshades/shades,\n)\n\n(\n\tred,\n)\n\nred = () { \"red, \" <> shades.shade() }\n"
        made.Release "colors" "v1.0.0"
        let app (dependencies: string) =
            write "app/i.toml" ("name = \"app\"\n\n[dependencies]\n" + made.Taken "colors" "^1.0.0" + dependencies)
        app ""
        write "app/src/main.i" "(\n\tcolors/colors,\n)\n\nmain = () { print(colors.red()) }\n"

        // A git hook has variables that name its repository. Fetching must leave that repository as it is.
        write "mine/mine.txt" "mine\n"
        Directory.CreateDirectory(Path.Combine(made.Root, "mine")) |> ignore
        made.Git "mine" [ "init"; "-q" ]
        made.Release "mine" "v1.0.0"
        let state () =
            let mine = Path.Combine(made.Root, "mine")
            let _, head, _ = run made.Root "git" [ "-C"; mine; "log"; "--oneline"; "--decorate" ] []
            let _, status, _ = run made.Root "git" [ "-C"; mine; "status"; "--porcelain" ] []
            head, status
        let before = state ()
        let database = Path.Combine(made.Root, "mine", ".git")
        let code, _, errors = iWith [ "GIT_DIR", database; "GIT_INDEX_FILE", Path.Combine(database, "index") ] "lock"
        Assert.True((code = 0), errors)
        Assert.Equal(before, state ())
        File.Delete(Path.Combine(made.Root, "app", "i.lock"))
        empty cache

        // The newest release in every range is locked, and a release that comes later does not change the program.
        let code, _, errors = i "run"
        Assert.NotEqual(0, code)
        Assert.Contains("Run 'i lock'.", errors)
        let code, _, errors = i "lock"
        Assert.True((code = 0), errors)
        Assert.Contains("Locked 'shades' '1.1.0'", errors)
        shade "1.2"
        Assert.Equal((0, "", ""), i "lock")
        Assert.Equal((0, "red, light 1.1\n", ""), i "run")

        // Nor does a tag that moves to another commit: the lock keeps the one that it has.
        write "shades/src/shades.i" "(\n\tshade,\n)\n\nshade = () { \"moved\" }\n"
        made.Release "shades" "v1.1.0"
        Assert.Equal((0, "", ""), i "lock")
        empty cache
        let code, output, errors = i "run"
        Assert.True((code = 0), errors)
        Assert.Equal("red, light 1.1\n", output)

        // A range that the locked release is not in asks for a new lock.
        app (made.Taken "shades" "^1.2.0")
        let code, _, errors = i "run"
        Assert.NotEqual(0, code)
        Assert.Contains("asks for shades ^1.2.0, and i.lock has 1.1.0. Run 'i lock'.", errors)
        let code, _, errors = i "lock"
        Assert.True((code = 0), errors)
        Assert.Contains("Changed 'shades' from '1.1.0' to '1.2.0'", errors)

        // What the cache lacks is fetched, and checked against the lock.
        empty cache
        let code, output, errors = i "run"
        Assert.True((code = 0), errors)
        Assert.Equal("red, light 1.2\n", output)
        Assert.Contains("Fetching ", errors)
        let lock = Path.Combine(made.Root, "app", "i.lock")
        let recorded = File.ReadAllText lock
        let at = recorded.IndexOf "sha256:" + "sha256:".Length
        File.WriteAllText(lock, recorded.Substring(0, at) + (if recorded[at] = '0' then "1" else "0") + recorded.Substring(at + 1))
        empty cache
        let code, _, errors = i "fetch"
        Assert.Equal(1, code)
        Assert.Contains("has other files than i.lock records", errors)
        File.WriteAllText(lock, recorded)

        // A conflict says who asks for what.
        app (made.Taken "shades" "^2.0.0")
        let code, _, errors = i "lock"
        Assert.Equal(1, code)
        Assert.Contains("is what all ask for", errors)
        Assert.Contains("'colors 1.0.0' asks for '^1.0.0'", errors))

[<Fact>]
let ``Locking and fetching do what they say, or fail`` () =
    repositories [ "shades"; "colors" ] (fun made ->
        let write = made.Write
        write "shades/src/shades.i" "(\n\tshade,\n)\n\nshade = () { \"light\" }\n"
        made.Release "shades" "v1.0.0"
        write "colors/i.toml" ("name = \"colors\"\n\n[dependencies]\n" + made.Taken "shades" "^1.0.0")
        write "colors/src/colors.i" "(\n\tshades/shades,\n)\n\n(\n\tred,\n)\n\nred = () { \"red, \" <> shades.shade() }\n"
        made.Release "colors" "v1.0.0"
        // The package of the program's own that takes the place of 'shades' asks for 'tints', which only it does.
        write "tints/i.toml" "name = \"tints\"\n"
        Directory.CreateDirectory(Path.Combine(made.Root, "tints")) |> ignore
        made.Git "tints" [ "init"; "-q" ]
        write "tints/src/tints.i" "(\n\ttint,\n)\n\ntint = () { \"pale\" }\n"
        made.Release "tints" "v1.0.0"
        write "own/i.toml" ("name = \"shades\"\n\n[dependencies]\n" + made.Taken "tints" "^1.0.0")
        write "own/src/shades.i" "(\n\ttints/tints,\n)\n\n(\n\tshade,\n)\n\nshade = () { tints.tint() }\n"
        write "app/i.toml" ("name = \"app\"\n\n[dependencies]\n" + made.Taken "colors" "^1.0.0"
                            + "\n[overrides]\nshades = { path = \"../own\" }\n")
        write "app/src/main.i" "(\n\tcolors/colors,\n)\n\nmain = () { print(colors.red()) }\n"

        // A relative cache would be another one for each directory that the programs of 'i' run in.
        let code, _, errors = made.I [ "I_PACKAGES", "cache" ] [ "lock"; "app" ]
        Assert.Equal(1, code)
        Assert.Contains("I_PACKAGES must be an absolute path", errors)
        let i (arguments: string list) = made.I [ "I_PACKAGES", Path.Combine(made.Root, "cache") ] arguments
        let code, _, errors = i [ "fetch"; "app" ]
        Assert.Equal(1, code)
        Assert.Contains("which would say what to fetch. Run 'i lock'.", errors)
        let code, _, errors = i [ "lock"; "app/i.toml" ]
        Assert.True((code = 0), errors)
        Assert.Contains("Locked 'tints' '1.0.0'", errors)
        let code, output, errors = i [ "run"; "app" ]
        Assert.True((code = 0), errors)
        Assert.Equal("red, pale\n", output)
        let code, _, errors = i [ "fetch"; "nowhere" ]
        Assert.Equal(1, code)
        Assert.Contains("There is no 'nowhere/i.toml'.", errors))

[<Fact>]
let ``A program adds, updates, and removes dependencies`` () =
    repositories [ "colors" ] (fun made ->
        let write = made.Write
        let color (name: string) (tag: string) =
            write "colors/src/colors.i" $"(\n\tcolor,\n)\n\ncolor = () {{ \"{name}\" }}\n"
            made.Release "colors" tag
        color "red" "v1.0.0"
        write "lib/i.toml" "name = \"lib\"\n"
        write "lib/src/lib.i" "(\n\tname,\n)\n\nname = () { \"lib\" }\n"
        // A source of NuGet in a directory, so that the test needs no network.
        let feed = Path.Combine(made.Root, "feed")
        Directory.CreateDirectory feed |> ignore
        /// A package of the source with no files, which needs these.
        let package (name: string) (version: string) (needs: string) =
            use archive = ZipFile.Open(Path.Combine(feed, $"{name}.{version}.nupkg"), ZipArchiveMode.Create)
            use writer = new StreamWriter(archive.CreateEntry($"{name}.nuspec").Open())
            writer.Write(
                "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
                + "<package xmlns=\"http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd\"><metadata>"
                + $"<id>{name}</id><version>{version}</version><authors>test</authors><description>Of a test.</description>"
                + $"<dependencies>{needs}</dependencies></metadata></package>\n")
        let publish (version: string) = package "Local.Lib" version ""
        publish "1.2.3"
        publish "2.0.0-beta.1"
        write "app/nuget.config" (
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
            + $"<configuration><packageSources><clear /><add key=\"local\" value=\"{feed}\" /></packageSources></configuration>\n")
        write "app/i.toml" "name = \"app\" # the program\n"
        let i (arguments: string list) =
            made.I [ "I_PACKAGES", Path.Combine(made.Root, "cache"); "NUGET_PACKAGES", Path.Combine(made.Root, "nuget") ] arguments
        let manifest () = File.ReadAllText(Path.Combine(made.Root, "app", "i.toml")).ReplaceLineEndings("\n")
        let colors = Uri(Path.Combine(made.Root, "colors")).AbsoluteUri
        let code, _, errors = i [ "add"; "local.lib"; colors; "./lib"; "--project"; "app" ]
        Assert.True((code = 0), errors)
        let expected =
            "name = \"app\" # the program\n\n[dependencies]\n\"Local.Lib\" = \"^1.2.3\"\n"
            + $"colors = {{ git = \"{colors}\", version = \"^1.0.0\" }}\nlib = {{ path = \"../lib\" }}\n"
        Assert.Equal(expected, manifest ())
        let lockedNuGet () = File.ReadAllText(Path.Combine(made.Root, "app", "packages.lock.json"))
        Assert.Contains("\"resolved\": \"1.2.3\"", lockedNuGet ())
        // The dependencies can come before the sources of the program.
        write "app/src/main.i" "(\n\tcolors/colors,\n\tlib/lib,\n)\n\nmain = () { print(colors.color() <> \", \" <> lib.name()) }\n"
        let code, output, errors = i [ "run"; "app" ]
        Assert.True((code = 0), errors)
        Assert.Equal("red, lib\n", output)

        // 'update' takes the newer release of the repository, and raises the range of the NuGet package.
        color "crimson" "v1.1.0"
        publish "1.3.0"
        let code, _, errors = i [ "update"; "--project"; "app" ]
        Assert.True((code = 0), errors)
        Assert.Contains("Changed 'colors' from '1.0.0' to '1.1.0'", errors)
        Assert.Contains("Changed 'Local.Lib' from '^1.2.3' to '^1.3.0'", errors)
        let code, output, errors = i [ "run"; "app" ]
        Assert.True((code = 0), errors)
        Assert.Equal("crimson, lib\n", output)
        Assert.Contains("\"resolved\": \"1.3.0\"", lockedNuGet ())

        // 'list' and 'why' answer from the manifests, the lock, and what NuGet restored.
        let code, output, errors = i [ "list"; "--project"; "app" ]
        Assert.True((code = 0), errors)
        let listed =
            $"colors 1.1.0     git {colors}\nlib              directory ../lib\nLocal.Lib 1.3.0  NuGet\n"
        Assert.Equal(listed, output.ReplaceLineEndings("\n"))
        let code, output, errors = i [ "why"; "local.lib"; "--project=app" ]
        Assert.True((code = 0), errors)
        Assert.Equal("app -> Local.Lib 1.3.0\n", output.ReplaceLineEndings("\n"))

        // A build keeps to the lock of NuGet, and 'lock' records what the manifest asks for anew.
        publish "1.4.0"
        let path = Path.Combine(made.Root, "app", "i.toml")
        File.WriteAllText(path, (manifest ()).Replace("\"^1.3.0\"", "\"^1.4.0\""))
        let code, _, errors = i [ "run"; "app" ]
        Assert.NotEqual(0, code)
        Assert.Contains("Run 'i lock'", errors)
        let code, _, errors = i [ "lock"; "app" ]
        Assert.True((code = 0), errors)
        Assert.Contains("\"resolved\": \"1.4.0\"", lockedNuGet ())

        // What NuGet cannot restore leaves the files of the project as they were.
        package "Local.Broken" "1.0.0" "<dependency id=\"Local.Missing\" version=\"1.0.0\" />"
        let before = manifest (), lockedNuGet ()
        let code, _, errors = i [ "add"; "Local.Broken"; "--project"; "app" ]
        Assert.Equal(1, code)
        Assert.Contains("so i.toml stays as it was", errors)
        Assert.Equal(before, (manifest (), lockedNuGet ()))

        let code, _, errors = i [ "remove"; "colors"; "--project"; "app" ]
        Assert.True((code = 0), errors)
        Assert.DoesNotContain("colors", manifest ())
        Assert.False(File.Exists(Path.Combine(made.Root, "app", "i.lock")))
        let code, _, errors = i [ "add"; "colors"; "--project"; "app" ]
        Assert.Equal(1, code)
        Assert.Contains("No source of nuget.config has a package 'colors'.", errors)
        let code, _, errors = i [ "remove"; "local.lib"; "--project"; "app" ]
        Assert.True((code = 0), errors)
        Assert.False(File.Exists(Path.Combine(made.Root, "app", "packages.lock.json"))))

[<Fact>]
let ``A call in a package of a repository reads only the files of that package`` () =
    repositories [ "colors" ] (fun made ->
        let write = made.Write
        let library (path: string) (tag: string) =
            write
                "colors/src/colors.i"
                ("(\n\t(#Files) = std/system/files,\n)\n\n(\n\tred,\n)\n\n"
                 + "text = (path : String) <- (files : #Files) -> String { files.read(path) }\n\n"
                 + $"red = () {{ @text(\"{path}\") }}\n")
            made.Release "colors" tag
        write "colors/red.txt" "red"
        library "red.txt" "v1.0.0"
        write "secret.txt" "secret"
        write "app/i.toml" ("name = \"app\"\n\n[dependencies]\n" + made.Taken "colors" "^1.0.0")
        write "app/src/main.i" "(\n\tcolors/colors,\n)\n\nmain = () { print(colors.red()) }\n"
        let i (arguments: string list) = made.I [ "I_PACKAGES", Path.Combine(made.Root, "cache") ] arguments
        let code, _, errors = i [ "lock"; "app" ]
        Assert.True((code = 0), errors)
        let code, output, errors = i [ "run"; "app" ]
        Assert.True((code = 0), errors)
        Assert.Equal("red\n", output)
        // A newer release reads a file of the computer.
        library (Path.Combine(made.Root, "secret.txt").Replace('\\', '/')) "v1.1.0"
        let code, _, errors = i [ "update"; "--project"; "app" ]
        Assert.True((code = 0), errors)
        let code, _, errors = i [ "run"; "app" ]
        Assert.NotEqual(0, code)
        Assert.Contains("A package of a repository reads only its own files", errors))

