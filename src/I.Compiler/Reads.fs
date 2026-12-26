// SPDX-License-Identifier: GPL-3.0-or-later

/// What the calls of '@' have read while a program was compiled [7.1]. It is a part of the program as the sources are, so
/// whoever keeps a compiled program asks whether it is still the same.
module I.Compiler.Reads

open System
open System.IO
open System.Security.Cryptography
open System.Text
open System.Text.Json

/// A path, and what was there before a call looked at it.
type Read = { Path: string; Held: string }

/// Identifies what is at a path: what a file holds, which names a directory has, or that there is neither.
let private held (path: string) : string =
    let identify (kind: string) (hash: byte[]) = $"{kind} {Convert.ToHexStringLower(hash, 0, 16)}"
    try
        if File.Exists path then
            use file = File.OpenRead path
            identify "file" (SHA256.HashData file)
        elif Directory.Exists path then
            let names = Directory.EnumerateFileSystemEntries path |> Seq.map Path.GetFileName |> Seq.sort
            identify "directory" (SHA256.HashData(Encoding.UTF8.GetBytes(String.Join('/', names))))
        else "nothing"
    with
    | :? IOException
    | :? UnauthorizedAccessException -> "unreadable"

/// Notes what is at a path now.
let look (path: string) : Read = { Path = path; Held = held path }

/// Whether the same is there still.
let isCurrent (read: Read) : bool = held read.Path = read.Held

/// Keeps what a compiled program has read beside it.
let save (file: string) (reads: Read list) : unit = File.WriteAllText(file, JsonSerializer.Serialize(Array.ofList reads))

/// What 'save' has kept, or nothing if there is no such file.
let load (file: string) : Read list =
    if File.Exists file then
        try List.ofArray (nonNull (JsonSerializer.Deserialize<Read[]>(File.ReadAllText file)))
        with :? JsonException -> []
    else []
