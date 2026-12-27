// SPDX-License-Identifier: GPL-3.0-or-later

/// The index of names, on which the report of unused names and the language server rest.
module I.Tests.IndexTests

open System
open System.Collections.Generic
open System.IO
open Xunit
open I.Compiler

/// The programs of the repository, each with its sources.
let private programs () : (string * Project.Source list) list =
    [ for parent in [ "pkgs"; "tools"; "examples" ] do
          for directory in Directory.GetDirectories(Support.pathOf parent) |> Array.sort do
              if File.Exists(Path.Combine(directory, Project.FileName)) then
                  let project = Project.load true directory
                  List.iter Interop.addReference (Support.referencesOf project)
                  yield directory, project.Sources
      for file in Directory.GetFiles(Support.pathOf "tests/run", "*.i") |> Array.sort do
          yield file, [ Project.script file (File.ReadAllText file) ] ]

/// What is wrong with the names of a module: each token that is a name has one meaning.
let private mistakes (unit: Compiler.Unit) : string list =
    let layout = unit.Layout.Value
    // A region has i code where its language has parsed some.
    let names = unit.Names.Value
    let index = { names with Regions = [ for o in names.Regions do if (layout.IndexOf o.Pos).IsSome then yield o ] }
    let found = Dictionary<Pos, Index.Occurrence list>()
    for occurrence in index.Occurrences do
        found[occurrence.Pos] <- occurrence :: (match found.TryGetValue occurrence.Pos with | true, others -> others | _ -> [])
    let at (pos: Pos) = $"{unit.Module.Module} ({pos.Line},{pos.Column})"
    // The path of a module, such as 'std/http', and a .NET type, such as 'System.Uri', are one name of several tokens.
    let mutable covered = 0
    [ for i, (pos, token) in Array.indexed layout.Tokens do
          if Tokens.isName token.Text && i >= covered then
              match found.TryGetValue pos with
              | true, [ one ] ->
                  let tokens = one.Text.Split('/', '.').Length
                  covered <- i + 2 * tokens - 1
                  match one.Symbol with
                  | _ when tokens > 1 -> ()
                  | _ when one.Text <> token.Text -> yield $"{at pos}: '{token.Text}' is noted as '{one.Text}'"
                  | Index.Unknown _ when token.Text.StartsWith '#' -> yield $"{at pos}: '{token.Text}' has no meaning"
                  | _ -> ()
              | true, several when (List.distinct several).Length = 1 -> yield $"{at pos}: '{token.Text}' is noted twice"
              | true, several ->
                  let symbols = String.Join(" and ", [ for one in several -> string one.Symbol ])
                  yield $"{at pos}: '{token.Text}' has several meanings: {symbols}"
              | _ -> yield $"{at pos}: '{token.Text}' is not noted"
      for pos in found.Keys do
          if (layout.IndexOf pos).IsNone then yield $"{at pos}: '{found[pos].Head.Text}' stands at no token" ]

[<Fact>]
let ``Every name in the i code of the repository has one meaning`` () =
    Support.register ()
    let session = Compiler.Session([], [], true)
    let seen = HashSet<string>()
    let wrong =
        Compiler.onLargeStack (fun () ->
            [ for name, sources in programs () do
                  let program = session.Analyze sources
                  for fault in program.Errors do Assert.Fail $"{name}: {fault.Message}"
                  for unit in program.Units do
                      if seen.Add unit.Parsed.Source.Path then yield! mistakes unit ])
    Assert.True(seen.Count > 100, string seen.Count)
    Assert.True(wrong.IsEmpty, $"{wrong.Length} mistakes, such as:\n" + String.Join("\n", List.truncate 40 wrong))
