// SPDX-License-Identifier: GPL-3.0-or-later

/// Every name in a module, with its place and what it stands for. One walk over the syntax tree finds them all, so
/// whatever asks about names gets the same answer: the report of names that nothing uses, and an editor that shows,
/// follows, or renames one.
module I.Compiler.Index

open System
open System.Collections.Generic
open I.Compiler.Tokens

/// What a name stands for. Two names mean the same if their symbols are equal.
type Symbol =
    /// What a function, a block, or a list of type parameters binds, by the place of the name there.
    | Local of Pos
    /// A definition at the top level of a module, by the path of the module and the name.
    | Global of path: string * name: string
    /// A name that every program has, or a .NET type.
    | Builtin of string
    | Module of path: string
    /// A label: that of a field of a type, or of a parameter of a function.
    | Label of owner: Symbol * name: string
    /// A name that is not defined, or a label of a set whose type has no name.
    | Unknown of string

/// A place where a name is written.
type Occurrence =
    { Pos: Pos
      /// The name as it is written there. The path of a module is one name.
      Text: string
      Symbol: Symbol
      /// The name gets its meaning here.
      Defines: bool
      /// The label that a name in a pattern takes as well: in '#Point(x, y)', 'x' is a label of '#Point' [4.16].
      Takes: Symbol option }

/// A name that a branch or a block binds.
type Binding =
    { Name: string
      /// The place of the name, and of the node of the tree that has it.
      Pos: Pos
      Node: Pos
      Symbol: Symbol
      /// The name of a service, which a branch can list only to require it.
      Service: bool
      mutable Mentioned: bool }

/// What the names mean that a definition does not bind.
type Outer =
    { Name: string -> Symbol
      /// The path of the module that an alias stands for, and the meaning of the names after 'alias.'.
      Module: string -> (string * (string -> Symbol)) option
      /// The nominal type of the value before the '.' at a place, if the checker knows it.
      Receiver: Pos -> Symbol option
      /// The label that the name at a place of a pattern takes, if the checker knows one.
      Label: Pos -> string option }

/// The bindings that are visible, by name.
type Scope = Map<string, Binding>

/// The names of a definition.
type Survey =
    { Occurrences: Occurrence list
      Bindings: Binding list
      /// The names that the definition mentions and does not bind, and the aliases before a '.'.
      Free: IReadOnlySet<string>
      Aliases: IReadOnlySet<string> }

/// What a function, or the definition of a type, gives its labels to. A function in another place has none.
type private Owner = Symbol option

/// Walks a definition. Without the tokens of the file, the place of a name that the tree does not note is that of the
/// node next to it. 'probe' gets the names that are visible where a name is mentioned.
type private Walker(layout: Layout option, outer: Outer, probe: Pos -> Scope -> unit) =
    let occurrences = List<Occurrence>()
    let bindings = List<Binding>()
    let free = HashSet<string>(StringComparer.Ordinal)
    let aliases = HashSet<string>(StringComparer.Ordinal)

    /// The labels that names in patterns take, by the places of the names.
    let taken = Dictionary<Pos, Symbol>()

    let isWritten (name: string) = isName name

    let near (at: Pos) (distance: int) =
        match layout with
        | Some layout -> defaultArg (layout.Near(at, distance)) at
        | None -> at

    let add (defines: bool) (at: Pos) (text: string) (symbol: Symbol) =
        if isWritten text then
            let label = match taken.TryGetValue at with | true, label when defines -> Some label | _ -> None
            occurrences.Add { Pos = at; Text = text; Symbol = symbol; Defines = defines; Takes = label }

    let mention = add false

    /// The names after the '..' in the brackets that open at a place.
    let rests (opener: int option) =
        match layout, opener with
        | Some layout, Some opener -> layout.Rests opener
        | _ -> []

    /// What a name means, which counts as a use of the binding that it finds.
    let meaning (scope: Scope) (name: string) : Symbol =
        match scope.TryFind name with
        | Some binding ->
            binding.Mentioned <- true
            binding.Symbol
        | None ->
            free.Add name |> ignore
            outer.Name name

    /// Notes a name that can be written with a module, as 'm.name'. Its first token is at 'at'.
    let qualified (scope: Scope) (at: Pos) (name: string) : Symbol =
        probe at scope
        match name.Split '.' with
        | [| alias; name |] ->
            aliases.Add alias |> ignore
            match outer.Module alias with
            | Some(path, member') ->
                mention at alias (Module path)
                let symbol = member' name
                mention (near at 2) name symbol
                symbol
            | None ->
                mention at alias (Unknown alias)
                mention (near at 2) name (Unknown name)
                Unknown name
        | _ ->
            let symbol = meaning scope name
            mention at name symbol
            symbol

    /// Adds a binding. A name that starts with '_' says that it is not mentioned, and one with a '#' inside is one that
    /// an expansion made, which no source can write [7.3].
    let bind (scope: Scope) (at: Pos) (node: Pos) (service: bool) (symbol: Symbol) (name: string) : Scope =
        add true at name symbol
        let binding =
            { Name = name
              Pos = at
              Node = node
              Symbol = symbol
              Service = service
              Mentioned = name.StartsWith '_' || name.LastIndexOf '#' > 0 }
        bindings.Add binding
        scope.Add(name, binding)

    let label (defines: bool) (owner: Owner) (at: Pos) (name: string) =
        match owner with
        | Some owner -> add defines at name (Label(owner, name))
        | None -> mention at name (Unknown name)

    /// Binds the type parameters of a list whose '[' is at a place.
    let typeParameters (scope: Scope) (opening: Pos) (names: string list) : Scope =
        names
        |> List.indexed
        |> List.fold (fun scope (i, name) ->
            let at = near opening (2 * i + 1)
            add true at name (Local at)
            scope.Add(name, { Name = name; Pos = at; Node = at; Symbol = Local at; Service = false; Mentioned = true })) scope

    member _.Survey =
        { Occurrences = List.ofSeq occurrences
          Bindings = List.ofSeq bindings
          Free = free
          Aliases = aliases }

    member _.Add(defines, at, text, symbol) = add defines at text symbol

    /// 'owner' is what the labels of the type belong to.
    member private x.Type(scope: Scope, owner: Owner, TypeX(at, node)) : unit =
        let go t = x.Type(scope, None, t)
        /// A label or a name stands before the type of its element, and '=' or ':' between them.
        let element (key: string option) (t: TypeX) =
            let (TypeX(at, _)) = t
            key |> Option.iter (label owner.IsSome owner (near at -2))
            x.Type(scope, (match owner, key with Some owner, Some key -> Some(Label(owner, key)) | _ -> None), t)
        match node with
        | TName(name, arguments) ->
            qualified scope at name |> ignore
            List.iter go arguments
        | TForeign name -> mention at name (Builtin name)
        | TLiteral _
        | TInsert _
        | THole -> ()
        | TSet(elements, others) ->
            for key, t in elements do element (match key with KLab l -> Some l | KPos _ -> None) t
            List.iter go (Others.toList others)
        | TParameters(elements, others) ->
            for key, name, _, t in elements do element (match key with KLab l -> Some l | KPos _ -> name) t
            List.iter go (Others.toList others)
        | TNeeds(services, variables) ->
            List.iter go services
            x.Variables(scope, variables, layout |> Option.bind (fun l -> l.IndexOf at))
        | TOr types -> List.iter go types
        | TBoth(a, b)
        | TWithout(a, b) ->
            go a
            go b
        | TFn arrows ->
            for arrow in arrows do
                x.Type(scope, owner, arrow.Input)
                List.iter go arrow.Needs
                if not arrow.NeedVars.IsEmpty then
                    let (TypeX(input, _)) = arrow.Input
                    // '(input) <- (needs)'
                    let needs = layout |> Option.bind (fun l -> l.IndexOf input |> Option.map (fun i -> l.Closing i + 2))
                    x.Variables(scope, arrow.NeedVars, needs)
                go arrow.Output
        | TGeneric(parameters, t) -> x.Type(typeParameters scope at parameters, owner, t)
        | TGroup t -> x.Type(scope, owner, t)
        | TApply(t, arguments) ->
            go t
            List.iter go arguments

    /// Notes the variables for needs that are written as '..N' in the brackets that open at an index.
    member private _.Variables(scope: Scope, names: string list, opener: int option) =
        for at, name in Seq.zip (rests opener) names do
            probe at scope
            mention at name (meaning scope name)

    /// What an expression that is called stands for, so that the labels of the call are those of its parameters.
    member private x.Target(scope: Scope, Expr(at, node)) : Owner =
        match node with
        | Var name when isWritten name ->
            match scope.TryFind name with
            | Some binding -> Some binding.Symbol
            | None -> Some(outer.Name name)
        | Get(Expr(_, Var alias), KLab name) when (Ast.isNominal name || not (scope.ContainsKey alias)) && (outer.Module alias).IsSome ->
            Some((snd (outer.Module alias).Value) name)
        | Get(_, KLab name) -> outer.Receiver at |> Option.map (fun owner -> Label(owner, name))
        | Instantiate(target, _) -> x.Target(scope, target)
        | _ -> None
        |> Option.filter (function Unknown _ | Builtin _ -> false | _ -> true)

    /// 'around' holds the scopes around the templates that contain the expression: what '~' inserts is evaluated there.
    member x.Expression(scope: Scope, around: Scope list, owner: Owner, Expr(at, node)) : unit =
        let go e = x.Expression(scope, around, None, e)
        match node with
        | Var name ->
            probe at scope
            mention at name (meaning scope name)
        | Get(Expr(p, Var alias), KLab name) when (Ast.isNominal name || not (scope.ContainsKey alias)) && (outer.Module alias).IsSome ->
            let path, member' = (outer.Module alias).Value
            aliases.Add alias |> ignore
            probe p scope
            mention p alias (Module path)
            mention (near at 1) name (member' name)
        | Get(e, key) ->
            go e
            match key with
            | KLab name -> label false (outer.Receiver at) (near at 1) name
            | KPos _ -> ()
        | Call(f, Expr(_, Set items)) ->
            go f
            x.Items(scope, around, x.Target(scope, f), items)
        | Set items -> x.Items(scope, around, None, items)
        | Macro(name, arguments, items) ->
            // The name follows the '@'.
            let target = qualified scope (near at 1) name
            for t in arguments do x.Annotation(scope, around, t)
            x.Items(scope, around, Some target, items)
        | Fn(parameters, branches) ->
            let scope = typeParameters scope at parameters
            // Beside '.. = x', a position has no name that a call can use [4.16].
            let named = branches |> List.forall (fun b -> match b.Pat with Pattern(_, PSet(_, { Labels = Some _ })) -> false | _ -> true)
            for branch in branches do x.Branch(scope, around, owner, named, branch)
        | Block(statements, last) -> x.Block(scope, around, statements, last)
        | Instantiate(target, arguments) ->
            go target
            for t in arguments do x.Annotation(scope, around, t)
        // The names of the caller of a macro are not those of the macro.
        | Quote template -> x.Expression(Map.empty, scope :: around, None, template)
        | Unquote inner -> x.Inserted(scope, around, inner)
        | _ -> List.iter go (Ast.children (Expr(at, node)))

    member private x.Items(scope: Scope, around: Scope list, owner: Owner, items: Item list) =
        for item in items do
            match item with
            | Elem e
            | Spread e -> x.Expression(scope, around, None, e)
            | Field(name, e) ->
                // The label and '=' stand before the value.
                label false owner (near (Ast.exprStart e) -2) name
                x.Expression(scope, around, None, e)

    /// A type in an expression, with what a template inserts into it.
    member private x.Annotation(scope: Scope, around: Scope list, t: TypeX) =
        x.Type(scope, None, t)
        for e in Ast.typeInsertions t do x.Inserted(scope, around, e)

    member private x.Inserted(scope: Scope, around: Scope list, e: Expr) =
        match around with
        | outside :: rest -> x.Expression(outside, rest, None, e)
        | [] -> x.Expression(scope, [], None, e)

    /// 'owner' is the function that the branch is a part of, if it has a name. 'named' says whether its positions have names.
    member private x.Branch(scope: Scope, around: Scope list, owner: Owner, named: bool, b: Branch) =
        // A default can use the services of the branch.
        let withServices =
            b.Services
            |> List.fold (fun inner (name, (TypeX(node, _) as t)) ->
                x.Annotation(scope, around, t)
                let at = near node -2
                bind inner at node true (Local at) name) scope
        let inner = x.Parameters(withServices, around, owner, named, b.Pat)
        b.Result |> Option.iter (fun t -> x.Annotation(scope, around, t))
        b.Guard |> Option.iter (fun guard -> x.Expression(inner, around, None, guard))
        x.Expression(inner, around, None, b.Body)

    /// The names of the parameters of a function are labels of its calls as well [4.16].
    member private x.Parameters(scope: Scope, around: Scope list, owner: Owner, named: bool, pattern: Pattern) : Scope =
        match owner, pattern with
        | Some owner, Pattern(_, PSet(elements, others)) ->
            let scope =
                elements
                |> List.fold (fun scope (key, q) ->
                    match key with
                    | KLab name ->
                        label true (Some owner) (near (Ast.patStart q) -2) name
                        x.Pattern(scope, around, Some Local, q)
                    | KPos _ ->
                        let symbol =
                            match Ast.patNamed q with
                            | [ at, name ] when named && at = Ast.patStart q -> fun _ -> Label(owner, Ast.parameterName name)
                            | _ -> Local
                        x.Pattern(scope, around, Some symbol, q)) scope
            Others.toList others |> List.fold (fun scope q -> x.Pattern(scope, around, Some Local, q)) scope
        | _ -> x.Pattern(scope, around, Some Local, pattern)

    /// Walks a pattern. 'binder' gives the symbol of a name that it binds, by its place. A default is evaluated where the
    /// names before it are bound.
    member private x.Pattern(scope: Scope, around: Scope list, binder: (Pos -> Symbol) option, Pattern(at, node)) : Scope =
        let bound (scope: Scope) (name: string) =
            match binder with
            | Some symbol -> bind scope at at false (symbol at) name
            | None -> scope
        match node with
        | PName name -> bound scope name
        | PAnn(name, t) ->
            x.Annotation(scope, around, t)
            match name with
            | Some name -> bound scope name
            | None -> scope
        | PCon(name, Pattern(_, PSet(elements, others))) ->
            let owner = qualified scope at name
            x.Elements(scope, around, binder, Some owner, elements, others)
        | PCon(name, inner) ->
            qualified scope at name |> ignore
            x.Pattern(scope, around, binder, inner)
        | PDefault(inner, value) ->
            x.Expression(scope, around, None, value)
            x.Pattern(scope, around, binder, inner)
        | PSet(elements, others) -> x.Elements(scope, around, binder, None, elements, others)
        | PInsert e ->
            x.Inserted(scope, around, e)
            scope
        | PWild
        | PLit _ -> scope

    member private x.Elements(scope, around, binder, owner: Owner, elements: (Key * Pattern) list, others: Others<Pattern>) : Scope =
        let scope =
            elements
            |> List.fold (fun scope (key, q) ->
                match key with
                | KLab name -> label false owner (near (Ast.patStart q) -2) name
                | KPos _ ->
                    let at = Ast.patStart q
                    outer.Label at |> Option.iter (fun name ->
                        taken[at] <- match owner with Some owner -> Label(owner, name) | None -> Unknown name)
                x.Pattern(scope, around, binder, q)) scope
        Others.toList others |> List.fold (fun scope q -> x.Pattern(scope, around, binder, q)) scope

    /// The names of a block are visible in the whole block [3.10].
    member private x.Block(scope: Scope, around: Scope list, statements: Stmt list, last: Expr) =
        let inner =
            statements
            |> List.fold (fun (inner: Scope) statement ->
                match statement with
                | Let(_, q, _) ->
                    Ast.patNamed q |> List.fold (fun inner (at, name) -> bind inner at at false (Local at) name) inner
                | TypeDef(at, name, _, _) ->
                    add true at name (Local at)
                    inner.Add(name, { Name = name; Pos = at; Node = at; Symbol = Local at; Service = false; Mentioned = true })
                | Do _ -> inner) scope
        for statement in statements do x.Statement(inner, around, Local, statement)
        x.Expression(inner, around, None, last)

    /// Walks a statement whose names are bound already. 'symbol' gives the symbol of a name that it defines.
    member x.Statement(scope: Scope, around: Scope list, symbol: Pos -> Symbol, statement: Stmt) =
        match statement with
        | Let(_, q, value) ->
            // The types, constructors, and defaults of the pattern.
            x.Pattern(scope, around, None, q) |> ignore
            let owner =
                match q with
                | Pattern(at, (PName _ | PAnn(Some _, _))) -> Some(symbol at)
                | _ -> None
            x.Expression(scope, around, owner, value)
        | Do(_, value) -> x.Expression(scope, around, None, value)
        | TypeDef(at, _, parameters, body) ->
            // The parameters stand after 'name = ['.
            let inner = typeParameters scope (near at 2) parameters
            x.Type(inner, Some(symbol at), body)
            for e in Ast.typeInsertions body do x.Inserted(scope, around, e)

/// The names that a statement defines at the top level, with their places.
let defined (statement: Stmt) : (Pos * string) list =
    match statement with
    | Let(_, q, _) -> Ast.patNamed q
    | TypeDef(at, name, _, _) -> [ at, name ]
    | Do _ -> []

/// The names of one top-level statement of a module. 'path' is that of the module.
let survey (layout: Layout option) (outer: Outer) (probe: Pos -> Scope -> unit) (path: string) (statement: Stmt) : Survey =
    let walker = Walker(layout, outer, probe)
    let names = defined statement
    for at, name in names do walker.Add(true, at, name, Global(path, name))
    let symbol at =
        match List.tryFind (fst >> (=) at) names with
        | Some(_, name) -> Global(path, name)
        | None -> Local at
    walker.Statement(Map.empty, [], symbol, statement)
    walker.Survey

/// A module with all of its names.
type Module =
    { Path: string
      /// The names in the imports and in the exports.
      Header: Occurrence list
      /// The statements with their names.
      Statements: (Stmt * Survey) list
      /// The i functions that the foreign regions define and call. The text is the name that their language uses.
      Regions: Occurrence list
      /// Where each symbol gets its meaning in this module.
      Definitions: Lazy<IReadOnlyDictionary<Symbol, Occurrence>> }

    member x.Occurrences : Occurrence seq =
        seq {
            yield! x.Header
            for _, survey in x.Statements do yield! survey.Occurrences
            yield! x.Regions
        }

let aliasOf (import: Import) = defaultArg import.Alias (Seq.last (import.Path.Split '/'))

/// Finds the names of a module as it is written.
let build
    (layout: Layout)
    (outer: Outer)
    (probe: Pos -> Scope -> unit)
    (path: string)
    (file: SourceFile)
    (regions: Occurrence list)
    : Module =
    let mention (at: Pos) (text: string) (symbol: Symbol) =
        { Pos = at; Text = text; Symbol = symbol; Defines = false; Takes = None }
    let header =
        [ for import in file.Imports do
              match import.Alias with
              | Some alias -> yield mention import.Pos alias (Module import.Path)
              | None -> ()
              for at, name in import.Names do
                  yield mention at name (outer.Name name)
              yield mention import.At import.Path (Module import.Path)
          for export in file.Exports do
              yield mention export.Pos export.Name (outer.Name export.Name) ]
    let statements = [ for s in file.Statements -> s, survey (Some layout) outer probe path s ]
    let definitions () : IReadOnlyDictionary<Symbol, Occurrence> =
        let found = Dictionary<Symbol, Occurrence>()
        for o in Seq.append (statements |> Seq.collect (fun (_, survey) -> survey.Occurrences)) regions do
            if o.Defines then found.TryAdd(o.Symbol, o) |> ignore
        found
    { Path = path
      Header = header
      Statements = statements
      Regions = regions
      Definitions = lazy definitions () }
