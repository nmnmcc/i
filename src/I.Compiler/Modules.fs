// SPDX-License-Identifier: GPL-3.0-or-later

/// Sections 3.13 and 3.14 of SPEC.md. Every top-level name of a module is rewritten to a name that is unique in
/// the program, and the modules follow the modules that they import. The checker and the back end see one block.
/// Because templates are rewritten too, their names denote what they denote where the macro is defined.
module I.Compiler.Modules

open System.Collections.Generic
open I.Compiler.Index
open System.Text.RegularExpressions

/// A name that is unique in the program: the name, and the path of its module after a '~', which no source name has. The
/// names of a program that is one file, whose module path is empty, do not change.
let unique (path: string) (name: string) = if path = "" then name else $"{name}~{path}"

/// The path of the module and the name of what an internal name stands for.
let symbol (internal': string) : Symbol =
    match internal'.IndexOf '~' with
    | -1 -> Global("", internal')
    | i -> Global(internal'.Substring(i + 1), internal'.Substring(0, i))

/// The internal name of another definition of the module that has a name.
let beside (internal': string) (name: string) : string =
    match internal'.IndexOf '~' with
    | -1 -> name
    | i -> name + internal'.Substring i

/// Removes the paths of modules from a name or a message. Where it has types of the same name from two modules, such as
/// '#Duration' of the program and that of 'std/system/time', each of a module is written as an import would name it, such as
/// 'time.#Duration', so that they can be told apart.
let display (text: string) =
    if not (text.Contains '~') then text
    else
        let typeName = @"(?<![\w#])(#?[A-Z]\w*)(?:~([a-z][\w/]*))?"
        let ambiguous =
            Regex.Matches(text, typeName)
            |> Seq.groupBy (fun m -> m.Groups[1].Value)
            |> Seq.choose (fun (name, found) ->
                let paths = found |> Seq.map (fun m -> m.Groups[2].Value) |> Seq.distinct |> Seq.toList
                if paths.Length > 1 then Some(name, paths) else None)
            |> Map.ofSeq
        let last (path: string) = path.Substring(path.LastIndexOf '/' + 1)
        let qualified =
            Regex.Replace(
                text,
                typeName,
                fun (m: Match) ->
                    let name, path = m.Groups[1].Value, m.Groups[2].Value
                    match ambiguous.TryFind name with
                    | Some paths when path <> "" ->
                        let short = paths |> List.filter (fun p -> p <> "" && last p = last path) |> List.length = 1
                        $"{(if short then last path else path)}.{name}"
                    | _ -> m.Value)
        Regex.Replace(qualified, @"(?<=\w)~[a-z][\w/]*", "")

/// The function that says how 'show' writes the values of nominal types of its module [5.8].
let sourceFunction = "to_source"

type ModuleSource =
    { /// The package name, then the path under 'src', without the extension.
      Module: string
      /// The packages whose modules this module can import: its own and its direct dependencies.
      Packages: string list
      File: SourceFile }

/// What a module shows to its importers, as internal names. A nominal type whose constructor it does not show is only
/// one of the types.
type Surface =
    { Path: string
      /// The names that the module exports, also those that the program does not use.
      Names: Set<string>
      Values: Map<string, string>
      Types: Map<string, string>
      /// The functions that values of the nominal types have, each with the name of the type.
      Functions: Map<string, string list>
      /// Whether the module can fail to show a name only because it has an error, which is reported there.
      Excuses: string -> bool }

type private Scope =
    { Values: Map<string, string>
      Types: Map<string, string>
      Modules: Map<string, Surface>
      /// Value names that an inner scope binds.
      Bound: Set<string>
      /// Type names that an inner scope binds.
      BoundTypes: Set<string>
      /// Whether a name can be missing only because of an error that is reported elsewhere.
      Excuses: string -> bool
      Faults: Faults }

/// A name that is not found keeps its spelling: every program has it, or the checker reports it.
let private find (scope: Scope) (table: Map<string, string>) (bound: Set<string>) (name: string) =
    if bound.Contains name then name
    else
        match table.TryFind name with
        | Some found -> found
        | None -> if scope.Excuses name then Broken else name

let private member' (scope: Scope) pos (alias: string) (name: string) (table: Surface -> Map<string, string>) =
    match scope.Modules.TryFind alias with
    | None ->
        if not (scope.Excuses alias) then scope.Faults.Report("3.14", pos, $"'{alias}' is not an imported module.")
        Broken
    | Some surface ->
        match (table surface).TryFind name with
        | Some found -> found
        | None ->
            if not (surface.Excuses name) then
                let hint =
                    match surface.Functions.TryFind name with
                    | Some services ->
                        // The first is that of the module's users, such as '#Sql' rather than the '#Connection' of its
                        // drivers, because it is declared first.
                        let listed = services |> List.map (fun service -> $"'{service}'") |> String.concat " and of "
                        $" It is a function of {listed}: a function that uses it names the service, as in '<- ({alias} : {services.Head})'."
                    | None -> ""
                let message =
                    // A constructor is a value and a type with one name, and a module can export only the type.
                    if surface.Types.ContainsKey name then $"The module '{alias}' exports the type '{name}' and not its constructor."
                    else $"The module '{alias}' does not export '{name}'.{hint}"
                scope.Faults.Report("3.14", pos, message)
            Broken

let private typeName (scope: Scope) pos (name: string) =
    match name.Split '.' with
    | [| alias; name |] -> member' scope pos alias name (fun s -> s.Types)
    | _ -> find scope scope.Types scope.BoundTypes name

let rec private typeX (scope: Scope) (TypeX(p, node)) : TypeX =
    let go = typeX scope
    TypeX(
        p,
        match node with
        | TName(name, arguments) -> TName(typeName scope p name, List.map go arguments)
        | TSet(elements, others) -> TSet([ for k, t in elements -> k, go t ], Others.map go others)
        | TNeeds(services, variables) -> TNeeds(List.map go services, variables)
        | TParameters(elements, others) ->
            TParameters([ for k, name, optional, t in elements -> k, name, optional, go t ], Others.map go others)
        | TOr members -> TOr(List.map go members)
        | TBoth(a, b) -> TBoth(go a, go b)
        | TWithout(a, b) -> TWithout(go a, go b)
        | TGroup t -> TGroup(go t)
        | TForeign name -> TForeign name
        | TLiteral value -> TLiteral value
        | THole -> THole
        | TInsert e -> TInsert(expression scope e)
        | TFn arrows ->
            TFn
                [ for a in arrows ->
                    { a with
                        Input = go a.Input
                        Needs = List.map go a.Needs
                        Output = go a.Output } ]
        | TGeneric(parameters, body) ->
            TGeneric(parameters, typeX { scope with BoundTypes = Set.union scope.BoundTypes (set parameters) } body)
        | TApply(target, arguments) -> TApply(go target, List.map go arguments)
    )

/// 'binder' renames the names that a top-level pattern defines. Inner patterns keep their names.
and private pattern (scope: Scope) (binder: string -> string) (Pattern(p, node)) : Pattern =
    Pattern(
        p,
        match node with
        | PInsert e -> PInsert(expression scope e)
        | PName n -> PName(binder n)
        | PAnn(n, t) -> PAnn(Option.map binder n, typeX scope t)
        // A default is written after its name in a set pattern, which resolves it where the earlier names are bound.
        | PDefault(inner, value) -> PDefault(pattern scope binder inner, expression scope value)
        | PWild
        | PLit _ -> node
        | PCon(name, inner) ->
            let target =
                match name.Split '.' with
                | [| alias; name |] ->
                    // A constructor is a value and a type with one name.
                    member' scope p alias name (fun s -> s.Values)
                | _ ->
                    if scope.Types.ContainsKey name && not (scope.Values.ContainsKey name) then
                        scope.Faults.Report("3.14", p, $"The constructor of '{name}' is not exported.")
                        Broken
                    else find scope scope.Types scope.BoundTypes name
            PCon(target, pattern scope binder inner)
        | PSet(elements, others) ->
            let _, resolved =
                elements
                |> List.fold (fun (scope: Scope, done') (k, q) ->
                    let resolved = k, pattern scope binder q
                    { scope with Bound = Set.union scope.Bound (set (Ast.patNames q)) }, resolved :: done') (scope, [])
            PSet(List.rev resolved, Others.map (pattern scope binder) others)
    )

and private expression (scope: Scope) (Expr(p, node) as e) : Expr =
    let go = expression scope
    let at node = Expr(p, node)
    match node with
    | Lit _
    | External _
    | Bind _ -> e
    | Var v when Ast.isNominal v && not (scope.Bound.Contains v || scope.Values.ContainsKey v) && scope.Types.ContainsKey v ->
        scope.Faults.Report("3.14", p, $"The constructor of '{v}' is not exported.")
        at (Var Broken)
    | Var v -> at (Var(find scope scope.Values scope.Bound v))
    | Get(Expr(_, Var alias), KLab name) when
        scope.Modules.ContainsKey alias
        && (Ast.isNominal name || not (scope.Bound.Contains alias || scope.Values.ContainsKey alias))
        ->
        at (Var(member' scope p alias name (fun s -> s.Values)))
    | Get(a, k) ->
        match a, k with
        | Expr(_, Var alias), KLab name ->
            match scope.Modules.TryFind alias with
            | Some surface when surface.Names.Contains name ->
                let explanation =
                    $"The module '{surface.Path}' exports '{name}', but '{alias}' is a value here. Import the name, as in '({name}) = {surface.Path}'."
                scope.Faults.Explain("4.13", p, explanation)
            | _ -> ()
        | _ -> ()
        at (Get(go a, k))
    | Set items -> at (Set(List.map (item scope) items))
    | Call(f, a) -> at (Call(go f, go a))
    | Give(a, b) -> at (Give(go a, go b))
    | Instantiate(a, arguments) -> at (Instantiate(go a, List.map (typeX scope) arguments))
    | Quote a -> at (Quote(go a))
    | Unquote a -> at (Unquote(go a))
    | Macro(name, types, arguments) ->
        let target =
            match name.Split '.' with
            | [| alias; name |] -> member' scope p alias name (fun s -> s.Values)
            | _ -> find scope scope.Values scope.Bound name
        let item =
            function
            | Elem e -> Elem(go e)
            | Field(label, e) -> Field(label, go e)
            | Spread e -> Spread(go e)
        at (Macro(target, List.map (typeX scope) types, List.map item arguments))
    | Fn(parameters, branches) ->
        let scope = { scope with BoundTypes = Set.union scope.BoundTypes (set parameters) }
        at (Fn(parameters, List.map (branch scope) branches))
    | Block(statements, last) ->
        let values, types =
            statements
            |> List.fold (fun (values, types) statement ->
                match statement with
                | Let(_, q, _) -> Set.union values (set (Ast.patNames q)), types
                | TypeDef(_, n, _, _) ->
                    (if Ast.isNominal n then Set.add n values else values), Set.add n types
                | Do _ -> values, types) (scope.Bound, scope.BoundTypes)
        let inner = { scope with Bound = values; BoundTypes = types }
        at (Block(List.map (statement inner id) statements, expression inner last))

and private item (scope: Scope) (i: Item) : Item =
    match i with
    | Elem e -> Elem(expression scope e)
    | Field(l, e) -> Field(l, expression scope e)
    | Spread e -> Spread(expression scope e)

and private branch (scope: Scope) (b: Branch) : Branch =
    let services = [ for name, t in b.Services -> name, typeX scope t ]
    // A default can use the services of the branch.
    let pat = pattern { scope with Bound = Set.union scope.Bound (set (List.map fst b.Services)) } id b.Pat
    let inner = { scope with Bound = Set.union scope.Bound (set (Ast.patNames b.Pat @ List.map fst b.Services)) }
    { b with
        Pat = pat
        Services = services
        Result = Option.map (typeX scope) b.Result
        Guard = Option.map (expression inner) b.Guard
        Body = expression inner b.Body }

and private statement (scope: Scope) (binder: string -> string) (s: Stmt) : Stmt =
    match s with
    | Let(p, q, e) -> Let(p, pattern scope binder q, expression scope e)
    | Do(p, e) -> Do(p, expression scope e)
    | TypeDef(p, name, parameters, body) ->
        let inner = { scope with BoundTypes = Set.union scope.BoundTypes (set parameters) }
        TypeDef(p, binder name, parameters, typeX inner body)

/// The names that the top level of a file defines.
let private definitions (statements: Stmt list) =
    let values =
        set [ for s in statements do
                  match s with
                  | Let(_, q, _) -> yield! Ast.patNames q
                  | TypeDef(_, n, _, _) when Ast.isNominal n -> n
                  | _ -> () ]
    let types = set [ for s in statements do match s with TypeDef(_, n, _, _) -> n | _ -> () ]
    values, types

/// A module of the standard library.
type LibrarySource =
    { Source: ModuleSource
      /// The names that the regions of the module can mean.
      Calls: string list }

/// Leaves of each module of the standard library only what the program can reach, so that a program pays for what it
/// uses: the functions and values that nothing mentions are not checked, and the regions of a module of which nothing
/// mentions a name that they can define are not read. Types stay, because they cost little. 'builtin' tells the names that
/// need no definition, and 'roots' are names that the compiler itself mentions.
let prune
    (builtin: string -> bool)
    (roots: (string * string) list)
    (program: ModuleSource list)
    (library: LibrarySource list)
    : ModuleSource list =
    let modules = dict [ for m in library -> m.Source.Module, m ]
    let bindings =
        dict [ for m in library ->
                 m.Source.Module,
                 Map [ for s in m.Source.File.Statements do
                           match s with
                           | Let(_, pattern, value) ->
                               for name in Ast.patNames pattern -> name, value
                           | _ -> () ] ]
    let types = dict [ for m in library -> m.Source.Module, snd (definitions m.Source.File.Statements) ]
    let calls =
        dict [ for m in library ->
                 m.Source.Module, [ for s in m.Source.File.Statements do match s with Do(_, call) -> yield call | _ -> () ] ]
    /// The names that each module imports, with the module that each is from.
    let imported =
        dict [ for m in library ->
                 m.Source.Module,
                 Map [ for import in m.Source.File.Imports do for _, name in import.Names -> name, import.Path ] ]
    let reachable = HashSet<struct (string * string)>()
    let regions = HashSet<string>()
    let pending = Stack<string * string>()
    let reach (path: string) (name: string) =
        if reachable.Add(struct (path, name)) then pending.Push((path, name))
    /// Reaches what a name that module 'm' mentions denotes there.
    let mention (m: ModuleSource) =
        let aliases = Map [ for import in m.File.Imports -> aliasOf import, import.Path ]
        let imported = Map [ for import in m.File.Imports do for _, name in import.Names -> name, import.Path ]
        fun (name: string) ->
            match name.Split '.' with
            | [| alias; name |] -> aliases.TryFind alias |> Option.iter (fun path -> reach path name)
            | _ when builtin name || aliases.ContainsKey name -> ()
            | _ -> reach (defaultArg (imported.TryFind name) m.Module) name
    let mentions (m: ModuleSource) (value: Expr) =
        let aliases = set [ for import in m.File.Imports -> aliasOf import ]
        Seq.iter (mention m) (Ast.uses aliases.Contains value)
    for path, name in roots do reach path name
    // What a definition that binds no name mentions runs when the module is evaluated.
    for m in library do
        for statement in m.Source.File.Statements do
            match statement with
            | Let(_, pattern, value) when Ast.patNames pattern |> List.forall (fun n -> n.StartsWith '_') ->
                mentions m.Source value
            | _ -> ()
    for m in program do
        for import in m.File.Imports do
            for _, name in import.Names do
                if not (Ast.isNominal name) then reach import.Path name
        for statement in m.File.Statements do
            match statement with
            | Let(_, _, value)
            | Do(_, value) -> mentions m value
            | TypeDef _ -> ()
    while pending.Count > 0 do
        let path, name = pending.Pop()
        match modules.TryGetValue path with
        | true, m ->
            match bindings[path].TryFind name, imported[path].TryFind name with
            | Some value, _ -> mentions m.Source value
            // A name that the module imports and exports.
            | None, Some origin -> reach origin name
            // Any other name that the module does not bind is one that its calls at the top level define.
            | None, None when calls[path] <> [] && not (types[path].Contains name) ->
                if regions.Add path then
                    List.iter (mentions m.Source) calls[path]
                    List.iter (mention m.Source) m.Calls
            // A value that the program constructs can be shown.
            | None, None -> if Ast.isNominal name && bindings[path].ContainsKey sourceFunction then reach path sourceFunction
        | _ -> ()
    let rec kept (path: string) (name: string) =
        match types.TryGetValue path with
        | true, names ->
            match imported[path].TryFind name with
            | Some origin -> kept origin name
            | None ->
                names.Contains name
                || reachable.Contains(struct (path, name))
                || (regions.Contains path && not (bindings[path].ContainsKey name))
        | _ -> true
    [ for m in library ->
        let path = m.Source.Module
        let file = m.Source.File
        let statements =
            file.Statements
            |> List.filter (function
                | Let(_, pattern, _) ->
                    let names = Ast.patNames pattern |> List.filter (fun n -> not (n.StartsWith '_'))
                    names.IsEmpty || names |> List.exists (fun name -> reachable.Contains(struct (path, name)))
                | Do _ -> regions.Contains path
                | TypeDef _ -> true)
        let file =
            { Imports =
                [ for import in file.Imports -> { import with Names = List.filter (snd >> kept import.Path) import.Names } ]
              Exports = file.Exports |> List.filter (fun export -> kept path export.Name)
              Statements = statements }
        { m.Source with File = file } ]

/// Orders modules so that each follows the modules that it imports, and returns each with these. An import that cannot
/// be followed is reported, and has no module. 'faults' takes the errors of a module.
let order (faults: ModuleSource -> Faults) (modules: ModuleSource list) : (ModuleSource * (Import * ModuleSource option) list) list =
    let byPath = dict [ for m in modules -> m.Module, m ]
    let visited = HashSet<string>()
    let result = List<ModuleSource * (Import * ModuleSource option) list>()
    let rec visit (chain: string list) (m: ModuleSource) =
        if visited.Add m.Module then
            let imports =
                [ for import in m.File.Imports do
                      let report message = (faults m).Report("3.13", import.At, message)
                      let package = import.Path.Split('/')[0]
                      let target =
                          match byPath.TryGetValue import.Path with
                          | _ when not (List.contains package m.Packages) ->
                              report $"The package '{package}' is not a dependency of this package."
                              None
                          | true, target when target.Module = m.Module || List.contains target.Module chain ->
                              report $"The modules import one another: '{import.Path}'."
                              None
                          | true, target ->
                              visit (m.Module :: chain) target
                              Some target
                          | _ ->
                              report $"The module '{import.Path}' was not found."
                              None
                      yield import, target ]
            result.Add((m, imports))
    List.iter (visit []) modules
    List.ofSeq result

/// Adds the imports of the prelude that a module uses, given the names that occur in its text. A definition or an
/// import of the module hides an item of the prelude.
let withPrelude (prelude: Import list) (used: Set<string>) (m: ModuleSource) : ModuleSource =
    let values, types = definitions m.File.Statements
    let taken =
        Set.unionMany
            [ values
              types
              set [ for import in m.File.Imports do
                        yield aliasOf import
                        yield! List.map snd import.Names ] ]
    let added =
        [ for import in prelude do
              let alias = aliasOf import
              let names = import.Names |> List.filter (fun (_, n) -> used.Contains n && not (taken.Contains n))
              let aliased = used.Contains alias && not (taken.Contains alias)
              if aliased || not names.IsEmpty then
                  // A name that no source can write, when the module uses the alias for something else.
                  let alias = if aliased then alias else "%" + alias
                  yield { import with Names = names; Alias = Some alias } ]
    { m with File = { m.File with Imports = m.File.Imports @ added } }

/// What a call at the top level of a module gives [7.1].
type Woven =
    { /// The definitions, with the names that the module can use as it writes them.
      Statements: Stmt list
      /// The names that it would define if it had no errors.
      Missing: string list
      /// The names of the module that it uses.
      Used: string list
      /// The texts that it has parsed as i, with their places in the file.
      Code: (Pos * string) list }

/// The names of a module after linking.
type Linked =
    { /// What the modules that import the module see.
      Surface: Surface
      /// The internal names of what the module can mention: its own, those that it imports, and the modules by their
      /// aliases.
      Values: Map<string, string>
      Types: Map<string, string>
      Modules: Map<string, Surface>
      Statements: Stmt list
      /// The definitions that the calls at the top level give, as the module would write them.
      Given: Stmt list
      /// The names of the module that these calls use.
      Used: string list
      /// The texts that these calls have parsed as i, with their places in the file.
      Code: (Pos * string) list
      /// A type as the module writes it, with internal names.
      Resolve: TypeX -> TypeX }

/// Resolves the names of a module. 'imports' has what each of its imports shows, if there is such a module. 'excuses'
/// tells the names that the module would define if it had no errors, 'names' has those that it exports, also if the
/// program does not use them, and 'builtin' tells those that need no definition.
/// 'weave' makes a call at the top level, given the resolved statements above it and the names that are visible there, as
/// the module writes them and as the program does.
let link
    (faults: Faults)
    (builtin: string -> bool)
    (weave: Stmt -> Lazy<Stmt list> -> (string * string) list -> Woven)
    (excuses: string -> bool)
    (names: Set<string>)
    (imports: (Import * Surface option) list)
    (m: ModuleSource)
    : Linked =
    let values, types = definitions m.File.Statements
    let own (names: Set<string>) = Map [ for n in names -> n, unique m.Module n ]
    /// The names that an import would provide if it had no errors.
    let missing = HashSet<string>()
    let excuses (name: string) = not (builtin name) && (missing.Contains name || excuses name)
    let mutable scope =
        { Values = own values
          Types = own types
          Modules = Map.empty
          Bound = Set.empty
          BoundTypes = Set.empty
          Excuses = excuses
          Faults = faults }
    let taken = HashSet<string>(Seq.append values types)
    for import, surface in imports do
        match surface with
        | None -> missing.UnionWith(aliasOf import :: List.map snd import.Names)
        | Some surface ->
            let alias = aliasOf import
            if scope.Modules.ContainsKey alias || values.Contains alias then
                faults.Report("3.10", import.Pos, $"'{alias}' is defined more than once.")
            scope <- { scope with Modules = scope.Modules.Add(alias, surface) }
            for at, name in import.Names do
                let value, type' = surface.Values.TryFind name, surface.Types.TryFind name
                if value.IsNone && type'.IsNone then
                    if not (surface.Excuses name) then
                        faults.Report("3.14", at, $"The module '{import.Path}' does not export '{name}'.")
                    missing.Add name |> ignore
                elif not (taken.Add name) then
                    faults.Report("3.10", at, $"'{name}' is defined more than once.")
                else
                    value |> Option.iter (fun v -> scope <- { scope with Values = scope.Values.Add(name, v) })
                    type' |> Option.iter (fun t -> scope <- { scope with Types = scope.Types.Add(name, t) })
    /// The statements of the module, with what its calls at the top level give in their places.
    let written = List<Stmt>()
    let given = List<Stmt>()
    let used = HashSet<string>()
    let code = List<Pos * string>()
    let absent = HashSet<string>()
    scope <- { scope with Excuses = fun name -> excuses name || absent.Contains name && not (builtin name) }
    let rec place (depth: int) (s: Stmt) =
        match s with
        | Do(at, _) ->
            if depth > 200 then fail "7.1" at "The expansion of this call does not terminate."
            // The errors of names are reported once every call has defined its own.
            let quiet = { scope with Faults = Faults() }
            let above = lazy [ for s in written -> statement quiet (unique m.Module) s ]
            // A type is not among the values if it has no constructor, or one that another module keeps.
            let hidden = scope.Types |> Map.filter (fun name _ -> not (scope.Values.ContainsKey name))
            let woven = weave (statement scope id s) above (Map.toList scope.Values @ Map.toList hidden)
            let values, types = definitions woven.Statements
            let add (names: Set<string>) table = names |> Set.fold (fun (table: Map<_, _>) n -> table.Add(n, unique m.Module n)) table
            scope <- { scope with Values = add values scope.Values; Types = add types scope.Types }
            absent.UnionWith woven.Missing
            used.UnionWith woven.Used
            code.AddRange woven.Code
            given.AddRange woven.Statements
            List.iter (place (depth + 1)) woven.Statements
        | _ -> written.Add s
    for s in m.File.Statements do faults.Attempt(ignore, fun () -> place 0 s)
    let shown = Dictionary<string, string option * string option>()
    // The names that the module defines and those that it imports are exported alike.
    let listed = HashSet<string>()
    for export in m.File.Exports do
        let name = export.Name
        let report message = faults.Report("3.14", export.Pos, message)
        if not (listed.Add name) then report $"'{name}' is exported more than once."
        match scope.Types.TryFind name, scope.Values.TryFind name with
        | Some type', constructor when export.Constructor ->
            if not (Ast.isNominal name) then report $"'{name}' has no constructor."
            elif constructor.IsNone then report $"The constructor of '{name}' is not exported."
            shown[name] <- (constructor, Some type')
        | Some type', _ -> shown[name] <- (None, Some type')
        | None, Some value when not export.Constructor -> shown[name] <- (Some value, None)
        | _ -> if not (scope.Excuses name) then report $"'{name}' is neither defined nor imported by this module."
    let exported = set [ for export in m.File.Exports -> export.Name ]
    let final = scope
    { Surface =
        { Path = m.Module
          Names = names
          Values = Map [ for pair in shown do match pair.Value with Some value, _ -> yield pair.Key, value | _ -> () ]
          Types = Map [ for pair in shown do match pair.Value with _, Some type' -> yield pair.Key, type' | _ -> () ]
          Functions =
            [ for s in written do
                  match s with
                  | TypeDef(_, name, _, TypeX(_, TSet(items, _))) when Ast.isNominal name && exported.Contains name ->
                      for item in items do
                          match item with
                          | KLab label, TypeX(_, (TFn _ | TGeneric _)) -> yield label, name
                          | _ -> ()
                  | _ -> () ]
            |> List.groupBy fst
            |> List.map (fun (label, found) -> label, List.map snd found)
            |> Map.ofList
          Excuses = fun name -> excuses name || exported.Contains name && not (shown.ContainsKey name) }
      Values = final.Values
      Types = final.Types
      Modules = final.Modules
      Statements = [ for s in written -> statement final (unique m.Module) s ]
      Given = List.ofSeq given
      Used = List.ofSeq used
      Code = List.ofSeq code
      Resolve = typeX final }
