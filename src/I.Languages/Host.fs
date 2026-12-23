// SPDX-License-Identifier: GPL-3.0-or-later

/// What the C# and F# languages share.
module internal I.Languages.Host

open System
open System.IO
open System.Reflection
open System.Security.Cryptography
open System.Text
open I.Compiler

/// The assemblies of .NET, without those of the compiler itself, and the references of the program.
let references (program: string list) : string list =
    let platform =
        match AppContext.GetData "TRUSTED_PLATFORM_ASSEMBLIES" with
        | :? string as list ->
            [ for path in list.Split Path.PathSeparator do
                  let name = string (Path.GetFileNameWithoutExtension path)
                  if [ "System"; "Microsoft.Win32"; "Microsoft.CSharp"; "netstandard"; "mscorlib" ]
                     |> List.exists (fun p -> name.StartsWith(p, StringComparison.Ordinal)) then
                      yield path ]
        | _ -> []
    platform @ [ typeof<I.Runtime.Data>.Assembly.Location; typeof<list<int>>.Assembly.Location ] @ program

/// A name for the type and the assembly of a region, so that equal regions have equal names.
let identifier (parts: string list) =
    let bytes = SHA256.HashData(Encoding.UTF8.GetBytes(String.Join("\000", parts)))
    Convert.ToHexString(bytes, 0, 8)

/// Exports the public static methods of the type of a region.
let compiled (image: byte[]) (typeName: string) (imports: ImportedFunction list) : Compiled =
    let t = nonNull ((Languages.Load image).GetType typeName)
    let hidden = set [ yield "iBind"; for i in imports -> i.Name ]
    let methods =
        t.GetMethods(BindingFlags.Public ||| BindingFlags.Static ||| BindingFlags.DeclaredOnly)
        |> Array.filter (fun m -> not m.IsSpecialName && not (hidden.Contains m.Name))
    let exports =
        [ for m in methods do
              if m.IsGenericMethodDefinition then
                  failHere "6.5" $"'{m.Name}' is generic. State the types of its parameters."
              let name = string (Char.ToLowerInvariant m.Name[0]) + m.Name.Substring 1
              yield Function(name, m) ]
    { Exports = exports
      Binder = if imports.IsEmpty then None else Some(nonNull (t.GetMethod "iBind")) }
