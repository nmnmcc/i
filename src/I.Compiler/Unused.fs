// SPDX-License-Identifier: GPL-3.0-or-later

/// Every name that a function or a block binds is mentioned [3.10], and so is every name that a module imports. A module
/// of a package also reaches every definition that it does not export [3.14].
module I.Compiler.Unused

open System
open System.Collections.Generic

/// The bindings of a module that nothing in it mentions, with what to report about each.
let bindings (m: Index.Module) : (Index.Binding * string) list =
    [ for _, survey in m.Statements do
          for binding in survey.Bindings do
              if not binding.Mentioned then
                  let message =
                      if binding.Service then
                          $"The function does not use '{binding.Name}' by name. Remove it from the list, or write '_' for the name to require the service."
                      else
                          $"'{binding.Name}' is never used. Remove it, or start its name with '_'."
                  yield binding, message ]

/// The bindings that something mentions in statements after the expansion of macros, by their nodes.
let mentioned (statements: Stmt list) : HashSet<struct (Pos * string)> =
    let outer: Index.Outer =
        { Name = Index.Unknown; Module = (fun _ -> None); Receiver = (fun _ -> None); Label = (fun _ -> None) }
    HashSet(
        seq {
            for statement in statements do
                for binding in (Index.survey None outer (fun _ _ -> ()) "" statement).Bindings do
                    if binding.Mentioned then yield struct (binding.Node, binding.Name)
        }
    )

/// What a module imports and neither uses nor exports, given the names that its calls at the top level use.
let imports (m: Index.Module) (file: SourceFile) (calls: string list) : (Pos * string) list =
    let exported = set [ for export in file.Exports -> export.Name ]
    let used (name: string) =
        exported.Contains name
        || List.contains name calls
        || m.Statements |> List.exists (fun (_, survey) -> survey.Free.Contains name)
    [ for import in file.Imports do
          let alias = Index.aliasOf import
          let idle = import.Names |> List.filter (snd >> used >> not)
          let mentionsModule =
              List.contains alias calls || m.Statements |> List.exists (fun (_, survey) -> survey.Aliases.Contains alias)
          if idle.Length = import.Names.Length && not mentionsModule then
              yield import.At, $"Nothing that '{import.Path}' provides is used. Remove the import."
          else
              for at, name in idle -> at, $"'{name}' is imported and never used." ]

/// The top-level definitions of a module of a package that nothing reaches. The roots are what the module exports and
/// what runs without being mentioned: the entry point, what its calls at the top level use, and what a definition that binds
/// no name mentions.
let definitions (m: Index.Module) (file: SourceFile) (roots: string list) : (Pos * string) list =
    let defined =
        [ for statement, survey in m.Statements ->
              Index.defined statement |> List.filter (fun (_, name) -> not (name.StartsWith '_')), survey.Free ]

    let mentions = Dictionary<string, IReadOnlySet<string>>(StringComparer.Ordinal)
    for names, mentioned in defined do
        for _, name in names do
            mentions[name] <- mentioned

    let reached = HashSet<string>(StringComparer.Ordinal)
    let rec reach (name: string) =
        match mentions.TryGetValue name with
        | true, others when reached.Add name -> Seq.iter reach others
        | _ -> ()

    for export in file.Exports do reach export.Name
    for root in roots do reach root
    for names, mentioned in defined do
        if names.IsEmpty then Seq.iter reach mentioned

    [ for names, _ in defined do
          for pos, name in names do
              if not (reached.Contains name) then yield pos, name ]
