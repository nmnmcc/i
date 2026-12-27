// SPDX-License-Identifier: GPL-3.0-or-later

/// The i code of the repository as an example for the editor: whatever is written there, an editor has to know.
module I.Tests.EditorSampleTests

open System
open System.IO
open Xunit
open I.Compiler
open I.Cli.Workspace
open I.Cli.Editor
open I.Cli.Completion

/// One name out of this many is examined. 'I_EVERY=1' examines them all, which takes minutes.
let private every =
    match Environment.GetEnvironmentVariable "I_EVERY" with
    | null
    | "" -> 211
    | value -> int value

/// The i files of the repository.
let private files () : string list =
    [ for directory in [ "pkgs"; "tools"; "examples"; "tests/run" ] do
          for file in Directory.GetFiles(Support.pathOf directory, "*.i", SearchOption.AllDirectories) |> Array.sort do
              if not (file.Contains "/obj/" || file.Contains "/bin/") then yield Path.GetFullPath file ]

/// A workspace whose analyses wait long enough for a busy machine. These tests are about names, not about how long the
/// editor waits.
let private sampled () =
    let workspace = Workspace()
    workspace.Patience <- TimeSpan.FromMinutes 2.0
    workspace

/// Every so many of the names in the repository, each with its file.
let private sample (workspace: Workspace) (every: int) : (View * Index.Occurrence) seq =
    seq {
        let mutable count = 0
        for file in files () do
            match workspace.View file with
            | None -> Assert.Fail $"'{file}' is not a part of its program."
            | Some view ->
                for _, survey in view.Unit.Names.Value.Statements do
                    for o in survey.Occurrences do
                        count <- count + 1
                        if count % every = 0 then yield view, o
    }

let private at (o: Index.Occurrence) (letters: int) : Place = { Line = o.Pos.Line; Column = o.Pos.Column + letters }

let private report (count: int) (wrong: string list) =
    Assert.True(count > 0)
    Assert.True(wrong.IsEmpty, $"{wrong.Length} of {count} are wrong, such as:\n" + String.Join("\n", List.truncate 60 wrong))

[<Fact>]
let ``Every name has an explanation and a definition`` () =
    Support.register ()
    Compiler.onLargeStack (fun () ->
        let workspace = sampled ()
        let mutable count = 0
        let wrong =
            [ for view, o in sample workspace every do
                  count <- count + 1
                  let place = $"{view.Unit.Module.Module}({o.Pos.Line},{o.Pos.Column}): '{o.Text}'"
                  match o.Symbol with
                  | Index.Unknown _ -> ()
                  // What a template binds has a type where the template is inserted [7.2].
                  | Index.Local _ when view.Unit.Parsed.Source.Text.Contains '`' -> ()
                  | _ -> if (hover view (at o 0)).IsNone then yield $"{place} has no explanation"
                  match o.Symbol with
                  | Index.Unknown _
                  | Index.Builtin _ -> ()
                  | _ -> if (definition view (at o 0)).IsNone then yield $"{place} has no definition" ]
        report count wrong)

[<Fact>]
let ``Every name is offered after its first letter`` () =
    Support.register ()
    Compiler.onLargeStack (fun () ->
        let workspace = sampled ()
        let mutable count = 0
        let wrong =
            [ for view, o in sample workspace every do
                  // The labels of a set that somebody writes are new names, unless a function or a type has them.
                  let isNew =
                      match o.Symbol with
                      // Nor does a template know the keys of what it inserts, as in '{ ~column }.schema' [7.2].
                      | Index.Unknown _ ->
                          (token view.Unit o.Pos -1 |> Option.map (fun (_, t) -> t.Text)) <> Some "."
                          || view.Unit.Parsed.Source.Text.Contains '`'
                      | Index.Label _ -> (try renamed view (at o 0) |> ignore; false with Refused message -> message.Contains "takes every label")
                      | _ -> false
                  if not o.Defines && not isNew && not (o.Text.Contains '.') then
                      count <- count + 1
                      let _, found, _ = complete view (at o (if o.Text.StartsWith '#' then 2 else 1))
                      if not (found |> List.exists (fun s -> s.Name = o.Text)) then
                          yield $"{view.Unit.Module.Module}({o.Pos.Line},{o.Pos.Column}): '{o.Text}' ({o.Symbol}) is not among {found.Length}" ]
        report count wrong)

/// Another name of the same kind, which nothing has.
let private another (name: string) =
    if name.StartsWith '#' then "#Fresh" + name.Substring 1
    elif Char.IsAsciiLetterUpper name[0] then "Fresh" + name
    else "fresh_" + name.TrimStart '_'

/// Whether a message says that a function no longer has the type that it has to have, because it names a parameter
/// otherwise.
let private namesAParameterOtherwise (name: string) (message: string) =
    let names (parameter: string) =
        Text.RegularExpressions.Regex.IsMatch(message, $@"[(,] ?{Text.RegularExpressions.Regex.Escape parameter} :")
    message.Contains "must be" && message.Contains "but it is" && names name && names (another name)

/// Whether a symbol is a label of a type that is only an abbreviation, such as 'Case = (name = String)'.
let private ofAnonymous (symbol: Index.Symbol) =
    match symbol with
    | Index.Label(Index.Global(_, name), _) -> not (name.StartsWith '#')
    | _ -> false

[<Fact>]
let ``Every name can get another one`` () =
    Support.register ()
    Compiler.onLargeStack (fun () ->
        let workspace = sampled ()
        let mutable count = 0
        let wrong =
            [ for view, o in sample workspace (23 * every) do
                  let canChange =
                      match o.Symbol with
                      // The compiler refers to it by its name.
                      | Index.Global("std/collections/arrays", "of") -> false
                      | _ ->
                          try renamed view (at o 0) <> (Unchecked.defaultof<_>, "")
                          with Refused _ -> false
                  if canChange then
                      count <- count + 1
                      match
                          (try
                              let edits = rename workspace view.Unit.Parsed.Source.Path (at o 0) (another o.Text)
                              if edits.IsEmpty then Some "No place changes." else None
                           with Refused message -> Some message)
                      with
                      // Sets of another type with the same label are spread into this one, as in '#Method(..raw, input
                      // = "")'.
                      | Some message when message.EndsWith $"There is no parameter '{o.Text}'." -> ()
                      // Nothing says that a set is of a type without a nominal name, so not all uses of its labels are
                      // known.
                      | Some message when ofAnonymous o.Symbol && message.Contains "the program would have an error" -> ()
                      // The name of a parameter is a part of the type of its function, so one that a type elsewhere names
                      // cannot change alone.
                      | Some message when namesAParameterOtherwise o.Text message -> ()
                      | Some message -> yield $"{view.Unit.Module.Module}({o.Pos.Line},{o.Pos.Column}): '{o.Text}': {message}"
                      | None -> () ]
        report count wrong)
