// SPDX-License-Identifier: GPL-3.0-or-later

/// What the C# and F# languages share.
module internal I.Languages.Host

open System
open System.Collections.Concurrent
open System.IO
open System.Reflection
open System.Reflection.Metadata
open System.Reflection.PortableExecutable
open System.Security.Cryptography
open System.Text
open I.Compiler

/// The assemblies of .NET, without those of the compiler itself, those of the shared frameworks that a region names,
/// and the references of the program.
let references (program: string list) (frameworks: string list) : string list =
    let platform =
        match AppContext.GetData "TRUSTED_PLATFORM_ASSEMBLIES" with
        | :? string as list ->
            [ for path in list.Split Path.PathSeparator do
                  let name = string (Path.GetFileNameWithoutExtension path)
                  let directory = string (Path.GetDirectoryName path)
                  if directory.Contains(Languages.AspNet, StringComparison.Ordinal) then
                      if List.contains Languages.AspNet frameworks then yield path
                  elif [ "System"; "Microsoft.Win32"; "Microsoft.CSharp"; "Microsoft.Extensions"; "netstandard"; "mscorlib" ]
                       |> List.exists (fun p -> name.StartsWith(p, StringComparison.Ordinal)) then
                      yield path ]
        | _ -> []
    platform @ [ typeof<I.Runtime.SetValue>.Assembly.Location; typeof<list<int>>.Assembly.Location ] @ program

/// The builds of the assemblies that decide what a region compiles to.
let private generator =
    [ typeof<Compiled>.Assembly; typeof<I.Runtime.SetValue>.Assembly; Assembly.GetExecutingAssembly() ]
    |> List.map (fun a -> string a.ManifestModule.ModuleVersionId)

/// What a C# or F# region says about itself: 'pure', and the name of a shared framework.
let private options (region: Region) : bool * string list =
    match List.ofArray (region.Argument.Split(' ', StringSplitOptions.RemoveEmptyEntries)) with
    | "pure" :: rest -> true, rest
    | rest -> false, rest

let frameworks (region: Region) : string list = snd (options region)

/// A name for all that decides the content of a region, so that equal regions have equal names.
let identifier (region: Region) (imports: ImportedFunction list) (program: string list) =
    let referenced =
        [ for path in program ->
              let file = FileInfo path
              $"{path} {file.Length} {file.LastWriteTimeUtc.Ticks}" ]
    let parts =
        [ region.Language; region.Path; string region.Line; region.Argument; region.Text; string Environment.Version ]
        @ [ for i in imports -> $"%A{i}" ]
        @ generator
        @ referenced
    let bytes = SHA256.HashData(Encoding.UTF8.GetBytes(String.Join("\000", parts)))
    Convert.ToHexString(bytes, 0, 12)

/// The fields of each assembly of types of i, by its path.
let private fieldsByAssembly = ConcurrentDictionary<string, string list>()

/// The names of the fields of the types of i that are among the references.
let private typeFields (references: string list) : Set<string> =
    set
        [ for path in references do
              if (string (Path.GetFileName path)).StartsWith("i.types.", StringComparison.Ordinal) then
                  yield!
                      fieldsByAssembly.GetOrAdd(
                          path,
                          fun (path: string) ->
                              use stream = File.OpenRead path
                              use reader = new PEReader(stream)
                              let metadata = reader.GetMetadataReader()
                              [ for handle in metadata.FieldDefinitions -> metadata.GetString((metadata.GetFieldDefinition handle).Name) ]
                      ) ]

let private identifiers = Text.RegularExpressions.Regex(@"[\p{L}_][\p{L}\p{Nd}_]*")

/// What was found in regions, by what decides it, so that an editor does not look twice.
let private found = ConcurrentDictionary<string, (string * string * int * int) list>()

/// The fields of types of i that a region mentions, which 'find' tells from what the compiler of its language knows. It is
/// only asked if the region has the name of such a field.
let fields
    (region: Region)
    (imports: ImportedFunction list)
    (references: string list)
    (find: unit -> (string * string * int * int) list)
    : (string * string * int * int) list =
    let names = typeFields references
    if names.IsEmpty || not (identifiers.Matches region.Text |> Seq.exists (fun m -> names.Contains m.Value)) then []
    else found.GetOrAdd(identifier region imports references, fun _ -> find ())

/// Compiled regions are kept, so that a region is compiled once. 'I_CACHE' names the directory.
let private cache =
    lazy
        match Environment.GetEnvironmentVariable "I_CACHE" with
        | null
        | "" -> Path.Combine(Environment.GetFolderPath Environment.SpecialFolder.LocalApplicationData, "i", "regions")
        | directory -> directory

/// The assembly of a region, from the cache or from the compiler of its language. The cache is optional, so a failure
/// to read or write it is not an error.
let image (name: string) (compile: unit -> byte[]) : byte[] =
    let path = Path.Combine(cache.Value, name + ".dll")
    try File.ReadAllBytes path
    with
    | :? IOException
    | :? UnauthorizedAccessException ->
        let bytes = compile ()
        try
            Directory.CreateDirectory cache.Value |> ignore
            // Another process can write the same file, so write it completely before it gets its name.
            let temporary = $"{path}.{Environment.ProcessId}"
            File.WriteAllBytes(temporary, bytes)
            File.Move(temporary, path, true)
        with
        | :? IOException
        | :? UnauthorizedAccessException -> ()
        bytes

/// Exports the public static methods of the type of a region. The methods of nested types are not exported.
let compiled (region: Region) (image: byte[]) (typeName: string) (hasImports: bool) : Compiled =
    let t = nonNull ((Languages.Load image).GetType typeName)
    let methods =
        t.GetMethods(BindingFlags.Public ||| BindingFlags.Static ||| BindingFlags.DeclaredOnly)
        |> Array.filter (fun m -> not m.IsSpecialName && m.Name <> "iBind")
    { Exports = [ for m in methods -> m.Name, m ]
      IsPure = fst (options region)
      Binder = if hasImports then Some(nonNull (t.GetMethod "iBind")) else None }
