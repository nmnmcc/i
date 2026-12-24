// SPDX-License-Identifier: GPL-3.0-or-later

/// Every name that a function or a block binds is mentioned [3.10], and so is every name that a module imports. A module
/// of a package also reaches every definition that it does not export [3.14].
module I.Compiler.Unused

open System
open System.Collections.Generic

/// A name that a branch or a block binds.
type private Binding =
    { Pos: Pos
      Name: string
      /// The name of a service, which a branch can list only to require it.
      Service: bool
      mutable Mentioned: bool }

/// What a list of statements binds and mentions.
type private Survey() =
    member val Bindings = List<Binding>()
    /// The names that are mentioned and that no binding of a branch or a block takes: top-level and imported names.
    member val Names = HashSet<string>(StringComparer.Ordinal)
    /// The names before a '.' that no binding takes: modules.
    member val Modules = HashSet<string>(StringComparer.Ordinal)

/// The bindings that are visible, by name.
type private Scope = Map<string, Binding>

let private survey (statements: Stmt list) : Survey =
    let found = Survey()

    let mention (scope: Scope) (name: string) =
        match scope.TryFind name with
        | Some binding -> binding.Mentioned <- true
        | None -> found.Names.Add name |> ignore

    /// A name that can be written with a module, as 'm.name'.
    let qualified (scope: Scope) (name: string) =
        match name.Split '.' with
        | [| alias; _ |] -> found.Modules.Add alias |> ignore
        | _ -> mention scope name

    /// Adds the binding of a name. A name that starts with '_' says that it is not mentioned, and a name with '#' is one
    /// that an expansion made, which no source can write [7.3].
    let bind (scope: Scope) (pos: Pos) (service: bool) (name: string) : Scope =
        if name.StartsWith '_' then
            scope
        else
            let binding = { Pos = pos; Name = name; Service = service; Mentioned = name.Contains '#' }
            found.Bindings.Add binding
            scope.Add(name, binding)

    let rec typ (TypeX(_, node)) =
        match node with
        | TName(name, arguments) ->
            qualified Map.empty name
            List.iter typ arguments
        | TLiteral _
        | TForeign _
        | THole -> ()
        | TSet(elements, rest) ->
            for _, t in elements do typ t
            Option.iter typ rest
        | TNeeds(services, _) -> List.iter typ services
        | TParameters(elements, rest) ->
            for _, _, _, t in elements do typ t
            Option.iter typ rest
        | TOr types -> List.iter typ types
        | TFn arrows ->
            for arrow in arrows do
                typ arrow.Input
                List.iter typ arrow.Needs
                typ arrow.Output
        | TGeneric(_, t)
        | TGroup t -> typ t
        | TApply(t, arguments) ->
            typ t
            List.iter typ arguments

    // 'outer' holds the scopes around the templates that contain the expression: what '~' inserts is evaluated there.
    let rec expression (scope: Scope) (outer: Scope list) (Expr(_, node) as e) =
        let go = expression scope outer
        match node with
        | Var name -> mention scope name
        | Get(Expr(_, Var name), KLab _) when not (scope.ContainsKey name) ->
            found.Modules.Add name |> ignore
            found.Names.Add name |> ignore
        | Macro(name, items) ->
            qualified scope name
            for item in items do
                match item with
                | Elem x
                | Field(_, x)
                | Spread x -> go x
        | Fn(_, branches) -> List.iter (branch scope outer) branches
        | Block(statements, last) -> block scope outer statements last
        | Instantiate(target, arguments) ->
            go target
            List.iter typ arguments
        // The names of the caller of a macro are not those of the macro.
        | Quote template -> expression Map.empty (scope :: outer) template
        | Unquote inner -> inserted scope outer inner
        | _ -> List.iter go (Ast.children e)

    and inserted (scope: Scope) (outer: Scope list) (e: Expr) =
        match outer with
        | around :: rest -> expression around rest e
        | [] -> expression scope [] e

    and branch (scope: Scope) (outer: Scope list) (b: Branch) =
        // A default can use the services of the branch.
        let withServices =
            b.Services
            |> List.fold (fun scope (name, (TypeX(at, _) as t)) ->
                typ t
                bind scope at true name) scope
        let inner = pattern withServices outer true b.Pat
        Option.iter typ b.Result
        Option.iter (expression inner outer) b.Guard
        expression inner outer b.Body

    /// Walks a pattern, and adds its names if 'binds'. A default is evaluated where the names before it are bound.
    and pattern (scope: Scope) (outer: Scope list) (binds: bool) (Pattern(p, node)) : Scope =
        match node with
        | PName name -> if binds then bind scope p false name else scope
        | PAnn(name, t) ->
            typ t
            match name with
            | Some name when binds -> bind scope p false name
            | _ -> scope
        | PCon(name, inner) ->
            qualified scope name
            pattern scope outer binds inner
        | PDefault(inner, value) ->
            expression scope outer value
            pattern scope outer binds inner
        | PSet(elements, _, rest) ->
            let scope = elements |> List.fold (fun scope (_, q) -> pattern scope outer binds q) scope
            match rest with
            | Some rest -> pattern scope outer binds rest
            | None -> scope
        | PInsert e ->
            inserted scope outer e
            scope
        | PWild
        | PLit _ -> scope

    /// The names of a block are visible in the whole block [3.10].
    and block (scope: Scope) (outer: Scope list) (statements: Stmt list) (last: Expr) =
        let inner =
            statements
            |> List.fold (fun (inner: Scope) statement ->
                match statement with
                | Let(_, q, _) ->
                    Ast.patNamed q |> List.fold (fun inner (at, name) -> bind inner at false name) inner
                | _ -> inner) scope
        for statement in statements do
            match statement with
            | Let(_, q, value) ->
                // The types, constructors, and defaults of the pattern; its names are bound already.
                pattern inner outer false q |> ignore
                expression inner outer value
            | Do(_, value) -> expression inner outer value
            | TypeDef(_, _, _, body) -> typ body
        expression inner outer last

    for statement in statements do
        match statement with
        | Let(_, q, value) ->
            pattern Map.empty [] false q |> ignore
            expression Map.empty [] value
        | Do(_, value) -> expression Map.empty [] value
        | TypeDef(_, _, _, body) -> typ body
    found

/// The bindings of the statements that nothing in them mentions, with what to report about each. The names that the top
/// level binds are not looked at.
let bindings (statements: Stmt list) : (Pos * string * string) list =
    [ for binding in (survey statements).Bindings do
          if not binding.Mentioned then
              let message =
                  if binding.Service then
                      $"The function does not use '{binding.Name}' by name. Remove it from the list, or write '_' for the name to require the service."
                  else
                      $"'{binding.Name}' is never used. Remove it, or start its name with '_'."
              yield binding.Pos, binding.Name, message ]

/// The bindings of the statements that something mentions.
let mentioned (statements: Stmt list) : HashSet<struct (Pos * string)> =
    HashSet(
        seq {
            for binding in (survey statements).Bindings do
                if binding.Mentioned then yield struct (binding.Pos, binding.Name)
        }
    )

/// What a module imports and neither uses nor exports, given the names that its regions call.
let imports (file: SourceFile) (calls: string list) : (Pos * string) list =
    let found = survey file.Statements
    let exported = set [ for export in file.Exports -> export.Name ]
    let used name = found.Names.Contains name || exported.Contains name || List.contains name calls
    [ for import in file.Imports do
          let alias = defaultArg import.Alias (Seq.last (import.Path.Split '/'))
          let idle = import.Names |> List.filter (used >> not)
          if idle.Length = import.Names.Length && not (found.Modules.Contains alias) then
              yield import.Pos, $"Nothing that '{import.Path}' provides is used. Remove the import."
          else
              for name in idle -> import.Pos, $"'{name}' is imported and never used." ]

/// The top-level definitions of a module of a package that nothing reaches. The roots are what the module exports and
/// what runs without being mentioned: the entry point, what its regions call, and what a definition that binds no name
/// mentions.
let definitions (file: SourceFile) (roots: string list) : (Pos * string) list =
    let defined =
        [ for statement in file.Statements do
              let names =
                  match statement with
                  | Let(_, q, _) -> Ast.patNamed q |> List.filter (fun (_, name) -> not (name.StartsWith '_'))
                  | TypeDef(pos, name, _, _) -> [ pos, name ]
                  | Do _ -> []
              yield names, (survey [ statement ]).Names ]

    let mentions = Dictionary<string, HashSet<string>>(StringComparer.Ordinal)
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
