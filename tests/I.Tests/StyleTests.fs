// SPDX-License-Identifier: GPL-3.0-or-later

/// The style documents of 'style/', whose examples are programs that the compiler accepts and 'i fmt' does not change,
/// and the rules of them that a test can check on the modules of the repository.
module I.Tests.StyleTests

open System
open System.IO
open System.Text.RegularExpressions
open Xunit
open I.Compiler

/// Each '```i' block of the documents, by its file and the line that it starts on.
let private blocks =
    [ for path in Directory.GetFiles(Support.pathOf "style", "*.md") |> Array.sort do
          let text = File.ReadAllText(path).Replace("\r\n", "\n")
          for found in Regex.Matches(text, "(?ms)^```i\n(.*?)^```$") do
              let line = text.Substring(0, found.Index).Split('\n').Length + 1
              yield $"{Path.GetFileName path}:{line}", found.Groups[1].Value ]

let examples = TheoryData<string>([| for name, _ in blocks -> name |])

[<Theory; MemberData(nameof examples)>]
let ``An example of the style documents compiles and is formatted`` (name: string) =
    let source = blocks |> List.find (fun (other, _) -> other = name) |> snd
    Support.register ()
    Compiler.compile Compiler.Debug "style" [] [ Project.script "example.i" source ] |> ignore
    Assert.Equal(source, Compiler.onLargeStack (fun () -> Formatter.format 0 "example.i" source))

// ---- the modules of the repository ----

/// The modules that others read, whose exports are documented: those of the packages, the package manager, and the
/// examples, but not their tests.
let modules =
    TheoryData<string>(
        [| for directory in [ "pkgs"; "tools"; "examples" ] do
               for path in Directory.GetFiles(Support.pathOf directory, "*.i", SearchOption.AllDirectories) |> Array.sort do
                   if not (path.EndsWith "_test.i") then
                       yield Path.GetRelativePath(Support.pathOf ".", path).Replace('\\', '/') |])

let private parse (path: string) (text: string) =
    let code, regions = Regions.split path text
    Compiler.onLargeStack (fun () -> Parser.parseModule 0 code), regions

let private linesOf (text: string) = text.Replace("\r\n", "\n").Split '\n'

let private isComment (line: string) = line.TrimStart().StartsWith("//", StringComparison.Ordinal)

/// The comment on the lines directly above a line, by its index.
let private commentAbove (lines: string[]) (index: int) =
    let mutable first = index
    while first > 0 && isComment lines[first - 1] do
        first <- first - 1
    [| for line in lines[first .. index - 1] -> line.Trim().TrimStart('/').Trim() |]

/// Whether a comment starts the file, after a license header if there is one, and a blank line follows it.
let private hasModuleComment (lines: string[]) =
    let rec from (start: int) =
        if start >= lines.Length then false
        elif lines[start].Trim() = "" then from (start + 1)
        elif not (isComment lines[start]) then false
        else
            let mutable upTo = start
            while upTo < lines.Length && isComment lines[upTo] do
                upTo <- upTo + 1
            (upTo = lines.Length || lines[upTo].Trim() = "")
            && (not (lines[start .. upTo - 1] |> Array.exists _.Contains("SPDX-License-Identifier")) || from upTo)
    from 0

/// Whether the first sentence of a comment begins with the name, after an article if there is one.
let private beginsWith (name: string) (comment: string[]) =
    match Array.tryHead comment with
    | None -> false
    | Some line ->
        let words = line.Split(' ', StringSplitOptions.RemoveEmptyEntries)
        let first =
            match List.ofArray words with
            | ("A" | "An" | "The") :: next :: _ -> next
            | next :: _ -> next
            | [] -> ""
        first.TrimEnd(',', ':', '.') = name

/// The line, by its index, on which a region declares what it exports under a name. A region of a language other than
/// C# and F#, such as '--- html page', declares its argument on the line that divides it off.
let private declaredIn (regions: Region list) (name: string) =
    let words = name.Split '_'
    let capital (word: string) = string (Char.ToUpperInvariant word[0]) + word.Substring 1
    // Names cross with each word capitalized to C#, and each but the first to F# [6.4].
    let pascal = words |> Array.map capital |> String.concat ""
    let camel = words[0] + (words |> Array.skip 1 |> Array.map capital |> String.concat "")
    regions
    |> List.tryPick (fun region ->
        let declaring (pattern: string) =
            linesOf region.Text
            |> Array.tryFindIndex (fun line -> Regex.IsMatch(line, pattern))
            |> Option.map (fun index -> region.Line - 1 + index)
        match region.Language with
        | "csharp" -> declaring (@"^\s*public static\b.*\b" + pascal + @"\s*[<(]")
        | "fsharp" -> declaring (@"^let\s+(rec\s+|inline\s+)*" + camel + @"\b")
        | _ -> if region.Argument = name then Some(region.Line - 2) else None)

/// The exports of a module that lack a doc comment that begins with their name. A case of a union needs none where the
/// union of the module has one.
let private undocumented (lines: string[]) (file: SourceFile) (regions: Region list) =
    let definitions =
        dict
            [ for statement in file.Statements do
                  for at, name in Index.defined statement do
                      yield name, (at.Line - 1, statement) ]
    let imported = set [ for import in file.Imports do for _, name in import.Names -> name ]
    let documented (name: string) (index: int) = beginsWith name (commentAbove lines index)
    let covered =
        set
            [ for statement in file.Statements do
                  match statement with
                  | TypeDef(at, name, _, TypeX(_, TOr members)) when documented name (at.Line - 1) ->
                      for TypeX(_, node) in members do
                          match node with
                          | TName(case, _) -> yield case
                          | _ -> ()
                  | _ -> () ]
    [ for export in file.Exports do
          let name = export.Name
          if name <> "main" && not (covered.Contains name) then
              match definitions.TryGetValue name with
              | true, (index, _) ->
                  if not (documented name index) then yield $"'{name}' on line {index + 1}"
              | _ when imported.Contains name -> ()
              | _ ->
                  match declaredIn regions name with
                  | Some index -> if not (documented name index) then yield $"'{name}' in a region, on line {index + 1}"
                  | None -> yield $"'{name}', which no line defines" ]

[<Theory; MemberData(nameof modules)>]
let ``A module has a comment, and each export a doc comment that begins with its name`` (file: string) =
    let text = File.ReadAllText(Support.pathOf file)
    let lines = linesOf text
    let parsed, regions = parse file text
    let missing =
        [ if not (hasModuleComment lines) then yield "the module"
          yield! undocumented lines parsed regions ]
    Assert.Empty missing

/// What every module of a package other than 'std' imports, by the path of the module [3.14].
let private prelude =
    lazy
        let text = File.ReadAllText(Support.pathOf "pkgs/std/src/prelude.i")
        dict [ for import in (fst (parse "prelude.i" text)).Imports -> import.Path, set (List.map snd import.Names) ]

[<Theory; MemberData(nameof modules)>]
let ``A module imports nothing that it has already`` (file: string) =
    let text = File.ReadAllText(Support.pathOf file)
    let parsed, _ = parse file text
    let repeated =
        [ for import in parsed.Imports do
              let own = import.Path.Substring(import.Path.LastIndexOf '/' + 1)
              if import.Alias = Some own then yield $"'{own} =', which names '{import.Path}' as it is named"
              elif not (file.StartsWith "pkgs/std/") && import.Alias.IsNone then
                  match prelude.Value.TryGetValue import.Path with
                  | true, names when import.Names |> List.forall (snd >> names.Contains) ->
                      yield $"'{import.Path}', which the prelude imports"
                  | _ -> () ]
    Assert.Empty repeated
