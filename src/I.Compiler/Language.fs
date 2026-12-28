// SPDX-License-Identifier: GPL-3.0-or-later

/// Regions [7.4], and the interface of the compilers of .NET languages, which a language of a region can call [6.4].
namespace I.Compiler

open System
open System.Collections.Generic
open System.IO
open System.Reflection
open System.Runtime.Loader
open System.Text.RegularExpressions

/// The lines between a divider and the next one.
type Region =
    { /// The function that reads the text, as the divider names it.
      Language: string
      /// The rest of the divider line.
      Argument: string
      Text: string
      Path: string
      /// The line of the first line of the text.
      Line: int
      /// The column at which the name of the language starts.
      Column: int
      /// The column at which the argument starts.
      ArgumentColumn: int }

/// An error in a region, at a line and column of its file.
type RegionFault = { Rule: string; Message: string; Line: int; Column: int }

exception RegionError of RegionFault list

/// The type of a parameter or result of a function that a region can call.
type ForeignType =
    /// 'typeof&lt;Void&gt;' is the result of a function that returns '()'.
    | Value of Type
    /// A type parameter.
    | Generic of name: string
    /// A generic type, of which an argument has a type parameter.
    | Applied of Type * ForeignType list

/// A definition above a region that the region can call.
type ImportedFunction =
    { Name: string
      Generics: string list
      /// The arguments, then one parameter for each need.
      Parameters: ForeignType list
      Result: ForeignType
      /// The number of parameters at the end that are needs.
      Needs: int }

module ForeignTypes =
    /// The type in the delegate that reaches the i function. A type parameter is 'Object' there.
    let rec erased (t: ForeignType) : Type =
        match t with
        | Value t -> t
        | Generic _ -> typeof<obj>
        | Applied(generic', arguments) -> generic'.MakeGenericType [| for a in arguments -> erased a |]

    /// A generic type with arguments.
    let applied (generic': Type) (arguments: ForeignType list) : ForeignType =
        let whole = Applied(generic', arguments)
        if arguments |> List.forall (fun (a: ForeignType) -> a.IsValue) then Value(erased whole) else whole

type Compiled =
    { /// The public static methods, by the names that the language gives them.
      Exports: (string * MethodInfo) list
      /// Whether the author promises that the types of the functions say everything that these do.
      IsPure: bool
      /// A static method that receives a delegate for each import, in order. It is absent when there are no imports.
      Binder: MethodInfo option }

type ILanguage =
    /// The name by which '#Compiler' finds it.
    abstract Name: string
    /// Compiles one region. 'references' are the paths of the assemblies that the program uses. Report the errors in
    /// the region with 'RegionError'.
    abstract Compile: region: Region * imports: ImportedFunction list * references: string list -> Compiled
    /// The .NET shared frameworks that a region uses in addition to the base library [6.4].
    abstract Frameworks: region: Region -> string list
    /// How the language writes the name of an i function.
    abstract Spelling: name: string -> string
    /// The generic unions of the language itself. A region sees a union of i as one of them if it has the same cases.
    abstract Unions: Type list

/// How names are spelled on each side of the boundary [6.4].
module Names =
    /// The i name of a .NET name: 'HTTPGet' is 'http_get'.
    let fromDotNet (name: string) = Text.Json.JsonNamingPolicy.SnakeCaseLower.ConvertName name

    /// The .NET name of an i name in Pascal case: 'http_get' is 'HttpGet'.
    let pascal (name: string) =
        name.Split('_', StringSplitOptions.RemoveEmptyEntries)
        |> Array.map (fun part -> string (Char.ToUpperInvariant part[0]) + part.Substring 1)
        |> String.concat ""

    /// The .NET name of an i name in camel case: 'http_get' is 'httpGet'.
    let camel (name: string) =
        match pascal name with
        | "" -> ""
        | s -> string (Char.ToLowerInvariant s[0]) + s.Substring 1

type Completion =
    { Label: string
      /// 'function', 'value', 'type', 'member', or 'keyword'.
      Kind: string }

type Target =
    /// A line and column in the file of the region.
    | InRegion of line: int * column: int
    /// A definition that the region imports.
    | Imported of name: string

/// What an editor needs in a region. A language implements it to support editors. Lines and columns are those of the
/// file, and start at 1.
type ILanguageService =
    /// The functions that a region defines, as they are written there, with their places.
    abstract Definitions: region: Region -> (string * int * int) list
    /// The names in a region that stand for types of i, with their places. 'isType' tells whether i has a type with a name. A
    /// name after a '.' is not one of i, and neither is one that the region opens.
    abstract Types: region: Region * isType: (string -> bool) -> (string * int * int) list
    /// The fields of types of i that a region reads or sets: each as it is written there, with the name of its type in .NET
    /// and its place.
    abstract Fields: region: Region * imports: ImportedFunction list * references: string list -> (string * string * int * int) list
    abstract Complete: region: Region * imports: ImportedFunction list * references: string list * line: int * column: int -> Completion list
    abstract Hover: region: Region * imports: ImportedFunction list * references: string list * line: int * column: int -> string option
    abstract Definition: region: Region * imports: ImportedFunction list * references: string list * line: int * column: int -> Target option
    /// The places in the region where the name at a place is written, with that of its definition.
    abstract References: region: Region * imports: ImportedFunction list * references: string list * line: int * column: int -> (int * int) list

/// The languages of regions, and the assemblies that they generate.
[<AbstractClass; Sealed>]
type Languages private () =
    static let languages = Dictionary<string, ILanguage>(StringComparer.Ordinal)
    static let images = Dictionary<string, byte[]>()
    static let loaded = Dictionary<string, Assembly>()
    static let imported = Dictionary<struct (string * int), ImportedFunction list>()
    static let typed = Dictionary<struct (string * int), string list>()
    static let named = Dictionary<struct (string * int), string list>()
    static let required = Dictionary<string, string list>()
    static let compilers = Dictionary<struct (string * string), ILanguage>()

    static do
        AssemblyLoadContext.Default.add_Resolving (fun _ name ->
            match loaded.TryGetValue(string name.Name) with
            | true, assembly -> assembly
            | _ -> null)

    /// The shared framework of ASP.NET Core, the one that a region can use in addition to .NET.
    static member AspNet = "Microsoft.AspNetCore.App"

    /// The builds of the assemblies that define languages.
    static member Identities : string list =
        lock languages (fun () ->
            [ for language in languages.Values -> string (language.GetType().Assembly.ManifestModule.ModuleVersionId) ]
            |> List.distinct
            |> List.sort)

    /// Records the shared frameworks that a generated assembly needs.
    static member internal Require(assembly: string, frameworks: string list) =
        lock required (fun () -> required[assembly] <- frameworks)

    static member internal FrameworksOf(assembly: string) : string list =
        lock required (fun () ->
            match required.TryGetValue assembly with
            | true, frameworks -> frameworks
            | _ -> [])

    /// The generic unions of all languages.
    static member internal Unions : Type list =
        lock languages (fun () -> [ for language in languages.Values do yield! language.Unions ])

    static member Register(language: ILanguage) =
        lock languages (fun () -> languages[language.Name] <- language)

    static member internal Record(region: Region, imports: ImportedFunction list, types: string list, names: string list) =
        lock imported (fun () ->
            imported[struct (region.Path, region.Line)] <- imports
            typed[struct (region.Path, region.Line)] <- types
            named[struct (region.Path, region.Line)] <- names)

    /// The internal names of the types of i that a region could name when it was last compiled.
    static member NamesOf(region: Region) : string list =
        lock imported (fun () ->
            match named.TryGetValue(struct (region.Path, region.Line)) with
            | true, names -> names
            | _ -> [])

    /// Takes note that a language of a file passes its text to a compiler, for the editor.
    static member internal Learn(region: Region, language: ILanguage) =
        lock compilers (fun () -> compilers[struct (region.Path, region.Language)] <- language)

    /// The compiler that reads a region as it is written, if the program has been compiled.
    static member CompilerOf(region: Region) : ILanguage option =
        lock compilers (fun () ->
            match compilers.TryGetValue(struct (region.Path, region.Language)) with
            | true, language -> Some language
            | _ -> None)

    /// The imports of a region when its program was last compiled.
    /// The assemblies of the types of i that a region uses, as of the last time that it was compiled.
    static member TypesOf(region: Region) : string list =
        lock imported (fun () ->
            match typed.TryGetValue(struct (region.Path, region.Line)) with
            | true, types -> types
            | _ -> [])

    static member ImportsOf(region: Region) : ImportedFunction list =
        lock imported (fun () ->
            match imported.TryGetValue(struct (region.Path, region.Line)) with
            | true, imports -> imports
            | _ -> [])

    static member Find(name: string) =
        lock languages (fun () ->
            match languages.TryGetValue name with
            | true, language -> Some language
            | _ -> None)

    /// Loads an assembly that a language generated, so that programs can reference it.
    static member Load(image: byte[]) : Assembly =
        lock images (fun () ->
            let assembly = Assembly.Load image
            let name = string (assembly.GetName().Name)
            match loaded.TryGetValue name with
            | true, existing -> existing
            | _ ->
                images[name] <- image
                loaded[name] <- assembly
                assembly)

    /// The text that stands for a public static method of a generated assembly in syntax [7.2].
    static member NameOf(method': MethodInfo) : string =
        let owner = nonNull method'.DeclaringType
        $"{owner.Assembly.GetName().Name}!{owner.FullName}!{method'.Name}"

    /// The method that a text stands for, if there is one.
    static member MethodOf(name: string) : MethodInfo option =
        // A name stands for a method that the type itself declares: what every object has, such as 'ToString', is not one
        // of them.
        let declared = BindingFlags.Public ||| BindingFlags.Static ||| BindingFlags.DeclaredOnly
        match name.Split '!' with
        | [| assembly; owner; method' |] ->
            lock images (fun () ->
                match loaded.TryGetValue assembly with
                | true, assembly ->
                    Option.ofObj (assembly.GetType owner) |> Option.bind (fun t -> Option.ofObj (t.GetMethod(method', declared)))
                | _ -> None)
        | _ -> None

    /// The image of a generated assembly.
    static member TryImage(name: string) : byte[] option =
        lock images (fun () ->
            match images.TryGetValue name with
            | true, image -> Some image
            | _ -> None)

module Regions =
    let private dividerLine = Regex(@"^---[ \t]+(?<language>\S+)(?:[ \t]+(?<argument>.*?))?[ \t]*\r?$")

    /// The language that a divider line names, if the line is one.
    let internal divider (line: string) : string option =
        let m = dividerLine.Match line
        if m.Success then Some m.Groups["language"].Value else None

    /// Splits a file into its i text, in which the lines of regions of other languages are blank, and these regions.
    let split (path: string) (text: string) : string * Region list =
        let lines = text.Split '\n'
        let regions = List<Region>()
        let body = List<string>()
        let mutable current : Region option = None
        let close () =
            current |> Option.iter (fun region -> regions.Add { region with Text = String.Join("\n", body) })
            body.Clear()
        let remaining =
            [| for index in 0 .. lines.Length - 1 do
                   let m = dividerLine.Match lines[index]
                   if m.Success then
                       close ()
                       let written (part: string) = m.Groups[part].Value
                       current <-
                           if written "language" = "i" then None
                           else
                               Some
                                   { Language = written "language"
                                     Argument = written "argument"
                                     Text = ""
                                     Path = path
                                     Line = index + 2
                                     Column = m.Groups["language"].Index + 1
                                     ArgumentColumn = m.Groups["argument"].Index + 1 }
                       ""
                   elif current.IsSome then
                       body.Add(lines[index].TrimEnd '\r')
                       ""
                   else lines[index] |]
        close ()
        String.Join("\n", remaining), List.ofSeq regions
