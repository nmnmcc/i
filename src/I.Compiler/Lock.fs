// SPDX-License-Identifier: GPL-3.0-or-later

/// What 'i.lock' records about the packages that come from git repositories, and where the cache keeps them. The package
/// manager writes the lock and fills the cache; loading a project only reads them.
module I.Compiler.Lock

open System
open System.IO
open System.Text.RegularExpressions
open NuGet.Versioning
open Tomlyn
open Tomlyn.Model
open I.Compiler

[<Literal>]
let FileName = "i.lock"

/// A package of the lock is not in the cache yet. The command line lets the package manager fetch it.
exception NotFetched of package: string

/// What a manifest asks for: a package in a git repository, at a released version of a range or at a commit.
type Origin =
    { Url: string
      /// The directory of the package in the repository, with '/' between its parts, or "" for the root.
      Directory: string
      /// The range as written, and what it takes.
      Version: (string * Versions.Range) option
      Commit: string option }

/// A package that the lock records.
type Locked =
    { Name: string
      Url: string
      Directory: string
      /// The version, unless a commit that has none was asked for.
      Version: NuGetVersion option
      Commit: string
      /// 'sha256:' and the hash of the files of the package, in hexadecimal.
      Hash: string }

/// The directory of the cache, which all programs share: that of the environment variable 'I_PACKAGES', or
/// '.i/packages' in the home directory. As in Go, the variable names an absolute path, because the programs that 'i'
/// starts run in other directories.
let cache () =
    match Environment.GetEnvironmentVariable "I_PACKAGES" with
    | null | "" -> Path.Combine(Environment.GetFolderPath Environment.SpecialFolder.UserProfile, ".i", "packages")
    | path when Path.IsPathFullyQualified path -> Path.TrimEndingDirectorySeparator(Path.GetFullPath path)
    | path -> raise (CompileError("3.13", $"I_PACKAGES must be an absolute path, and '{path}' is not one.", None))

/// Where the cache keeps a package of the lock.
let directoryOf (cache: string) (locked: Locked) =
    Path.Combine(cache, $"{locked.Name}-{locked.Hash.Substring 7}")

/// The full hash of a commit, which is that of SHA-1 or of SHA-256.
let isCommit (text: string) = Regex.IsMatch(text, "^([0-9a-f]{40}|[0-9a-f]{64})$")

/// An address that git can clone from: a URL, or the form 'user@host:path' of SSH. A user or a host that starts with '-'
/// could be read as an option of a program.
let isAddress (text: string) =
    Regex.IsMatch(text, @"^(https?|ssh|git|file)://[^\s]+$|^[A-Za-z0-9._][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*:[^\s]+$")

/// Whether two addresses name one repository: '.git' and a '/' at the end make no difference.
let sameRepository (left: string) (right: string) =
    let bare (url: string) =
        let trimmed = url.TrimEnd '/'
        if trimmed.EndsWith(".git", StringComparison.Ordinal) then trimmed.Substring(0, trimmed.Length - 4) else trimmed
    bare left = bare right

/// The directory of a repository that 'path' names from 'directory', or None if it is not in the repository.
let within (directory: string) (path: string) : string option =
    let parts = Collections.Generic.List<string>()
    let mutable outside = path.StartsWith '/' || path.StartsWith '\\' || path.Contains ':'
    for part in (directory + "/" + path.Replace('\\', '/')).Split '/' do
        match part with
        | "" | "." -> ()
        | ".." when parts.Count > 0 -> parts.RemoveAt(parts.Count - 1)
        | ".." -> outside <- true
        | name -> parts.Add name
    if outside then None else Some(String.Join('/', parts))

/// Whether a locked package is what a manifest asks for.
let satisfies (asked: Origin) (locked: Locked) =
    sameRepository asked.Url locked.Url
    && asked.Directory = locked.Directory
    && match asked.Version, asked.Commit, locked.Version with
       | Some(_, range), _, Some found -> Versions.matches range found
       | None, Some commit, _ -> commit = locked.Commit
       | _ -> false

/// How a message names what a manifest asks for.
let wanted (asked: Origin) =
    match asked.Version, asked.Commit with
    | Some(written, _), _ -> written
    | _, Some commit -> $"commit {commit.Substring(0, 12)}"
    | _ -> ""

/// How a message names what the lock has.
let found (locked: Locked) =
    match locked.Version with
    | Some v -> v.ToNormalizedString()
    | None -> $"commit {locked.Commit.Substring(0, 12)}"

/// Reports what is wrong with a file of a project, as an error of its packages [3.13].
let fail (path: string) (message: string) : 'a =
    raise (CompileError("3.13", $"{path}: {message}", None))

/// The packages that the lock in a directory records, or none if it has no lock.
let read (directory: string) : Locked list =
    let path = Path.Combine(directory, FileName)
    if not (File.Exists path) then []
    else
        let document =
            try nonNull (TomlSerializer.Deserialize<TomlTable>(File.ReadAllText path))
            with :? TomlException as e -> fail path e.Message
        match document.TryGetValue "version" with
        | true, (:? int64 as format) when format = 1L -> ()
        | _ -> fail path "This version of i cannot read this lock. Update i, or write the lock again with 'i lock'."
        let entry (package: TomlTable) =
            let text (key: string) =
                match package.TryGetValue key with
                | true, (:? string as value) -> Some value
                | false, _ -> None
                | _ -> fail path $"'{key}' of a package must be a string."
            let required key =
                match text key with
                | Some value -> value
                | None -> fail path $"A package has no '{key}'."
            let entry =
                { Name = required "name"
                  Url = required "git"
                  Directory = defaultArg (text "directory") ""
                  Version = text "version" |> Option.bind Versions.tryVersion
                  Commit = required "commit"
                  Hash = required "hash" }
            // The lock is a file of the project, which can come from anywhere, and what it says becomes paths.
            if not (Regex.IsMatch(entry.Name, "^[a-z][A-Za-z0-9_]*$")
                    && isAddress entry.Url
                    && (entry.Directory = "" || within "" entry.Directory = Some entry.Directory)
                    && isCommit entry.Commit
                    && Regex.IsMatch(entry.Hash, "^sha256:[0-9a-f]{64}$")) then
                fail path $"The package '{entry.Name}' is not recorded as i records one."
            entry
        match document.TryGetValue "package" with
        | true, (:? TomlTableArray as packages) -> [ for package in packages -> entry package ]
        | false, _ -> []
        | _ -> fail path "'package' must be an array of tables."
