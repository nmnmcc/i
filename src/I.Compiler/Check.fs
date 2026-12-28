// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

/// Section 4 of SPEC.md applied to programs: names, evaluation order, patterns, inference, and requirements.
module I.Compiler.Check

open System
open System.Collections.Generic
open System.Reflection
open System.Text.RegularExpressions
open FSharp.Reflection
open I.Compiler

/// A pattern whose types and constructors are resolved.
type Pat =
    { Pos: Pos
      Source: Pattern
      Shape: PatShape
      /// The value of a name whose key a set does not have [4.16].
      Default: Expr option
      /// The names of the positions of a set pattern, and its keys that have defaults.
      Parameters: Parameter list }

and PatShape =
    | Name of string
    | Wildcard
    | Literal of Lit
    | Annotated of string option * Ty
    /// A set or constructor pattern.
    | Fields of Def option * (Key * Pat) list * Others<Pat>

/// An element of a set, the member of its .NET type that holds it, and the conversions to .NET and from it.
type Part = Key * Reflection.MemberInfo * Interop.Marshal * Interop.Marshal

/// What a struct or a union of a region consists of. The parts are in the order in which .NET takes them.
type Crossing =
    /// A nominal type, or none for a tuple.
    | ByFields of Def option * Part list
    /// A union has a constructor for each case.
    | ByCases of (Reflection.ConstructorInfo * Interop.Marshal * Interop.Marshal) list
    /// An F# union has the number of its case, and a method that makes each one.
    | ByNames of tag: Reflection.MemberInfo * (Def * Reflection.MethodInfo * Part list) list

let keysOfParts (parts: Part list) : Key list = [ for key, _, _, _ in parts -> key ]

/// What the checker learns that the back end needs. An editor also wants the types of names, which 'noting' keeps.
type Facts(noting: bool) =
    let types = Dictionary<Pos, Ty>()
    let labels = Dictionary<Pos, string>()
    new() = Facts false
    /// The types of names by their places, and of the value before a '.' by the place of the '.'. The type of a service
    /// that a branch lists has the place where its type is written.
    member _.Types : IReadOnlyDictionary<Pos, Ty> = types
    /// The checker can visit a place again when it knows more, so the last type counts.
    member _.Note(at: Pos, t: Ty) = if noting then types[at] <- t
    /// The labels that names at positions of patterns take, by the places of the names: in '#Point(x, y)', 'x' is the
    /// label 'x' as well [4.16].
    member _.Labels : IReadOnlyDictionary<Pos, string> = labels
    member _.NoteLabel(at: Pos, label: string) = if noting then labels[at] <- label
    /// The constructor or type of each pattern.
    member val Patterns = Dictionary<Pattern, Pat>(HashIdentity.Reference)
    /// The types of the values that can reach a pattern with a type annotation.
    member val Domains = Dictionary<Pattern, HashSet<Ty>>(HashIdentity.Reference)
    member val TypeDefs = Dictionary<Stmt, Def>(HashIdentity.Reference)
    /// The nominal types whose source a function says [5.8].
    member val Sources = Dictionary<Stmt, Def list>(HashIdentity.Reference)
    /// The services that a branch receives.
    member val Services = Dictionary<Branch, (string * Def) list>(HashIdentity.Reference)
    /// The keys of each value that is spread into a set, if they are known: every member of its type has them, and the
    /// same ones on every visit. Then the set is made without looking at the value when the program runs.
    member val Spreads = Dictionary<Expr, Key list option>(HashIdentity.Reference)
    member val Externs = Dictionary<Expr, Interop.Method>(HashIdentity.Reference)
    /// The i functions that each 'Bind' passes to a region, converted to delegates.
    member val Binds = Dictionary<Expr, Interop.Marshal list>(HashIdentity.Reference)
    /// What each struct that a region uses consists of. A type parameter of a method stays one in the types.
    member val Structs = Dictionary<Type, Crossing>()

type TypeEntry =
    | Named of Def
    | Builtin of Ty
    | Parameter of Var
    | ArrayName
    /// The definition has an error.
    | Unknown

[<AllowNullLiteral>]
type Env(up: Env) =
    let names = Dictionary<string, Ty>()
    let types = Dictionary<string, TypeEntry>()
    member _.Up = up
    member _.Names = names
    member _.Types = types

    /// Removes the names and types for which 'holds' is true.
    member _.Forget(holds: string -> bool) =
        for name in Seq.filter holds (List.ofSeq names.Keys) do names.Remove name |> ignore
        for name in Seq.filter holds (List.ofSeq types.Keys) do types.Remove name |> ignore

    /// Runs a step without the names and types for which 'holds' is true.
    member x.Without(holds: string -> bool, step: unit -> 'a) : 'a =
        let kept (table: Dictionary<string, 'b>) = [ for pair in table do if holds pair.Key then yield pair ]
        let keptNames, keptTypes = kept names, kept types
        x.Forget holds
        try step ()
        finally
            for pair in keptNames do names[pair.Key] <- pair.Value
            for pair in keptTypes do types[pair.Key] <- pair.Value

    member x.TryName(n: string) : Ty option =
        match names.TryGetValue n with
        | true, t -> Some t
        | _ -> if isNull up then None else up.TryName n

    member x.TryType(n: string) : TypeEntry option =
        match types.TryGetValue n with
        | true, t -> Some t
        | _ -> if isNull up then None else up.TryType n

/// Whether a type mentions one of the parameters.
let rec private mentions (parameters: string list) (TypeX(_, node) as t) : bool =
    let given name = List.contains name parameters
    match node with
    | TName(name, _) when given name -> true
    | _ -> List.exists given (Ast.needVariables t) || List.exists (mentions parameters) (Ast.typeParts t)

/// The names that stand after '..' in the needs of the function types of a type.
let rec private needNames (TypeX(_, node) as t) : Set<string> =
    let found = Set.unionMany (set (Ast.needVariables t) :: List.map needNames (Ast.typeParts t))
    match node with
    | TGeneric(names, _) -> Set.difference found (set names)
    | _ -> found

/// What is known about a set while it is built from its items [4.13].
type private Row =
    { Values: Map<Key, Ty>
      /// The next position, while the number of positions is known.
      Next: int
      Positions: Ty option
      Labels: Ty
      /// The labels that the set can lack, and that have types of their own.
      Optional: Map<string, Ty>
      /// A value among the items has no values.
      IsEmpty: bool }

/// The type of a branch body and what it requires.
type private Outcome = Ty * Need

/// Where and why the keys of a pattern do not take those of the set of a constructed type.
let private misfit (constructor: string) (expected: Key list) (names: Parameter list) (subs: (Key * Pat) list) (others: Others<Pat>) =
    let listed (items: string list) =
        match List.rev items with
        | [] -> "nothing"
        | [ one ] -> one
        | last :: before -> String.concat ", " (List.rev before) + " and " + last
    let positions = expected |> List.filter (function KPos _ -> true | KLab _ -> false) |> List.length
    let labels = [ for key in expected do match key with KLab label -> yield label | KPos _ -> () ]
    let members =
        [ if positions > 0 then yield (if positions = 1 then "a value without a label" else $"{positions} values without labels")
          for label in labels -> $"'{label}'" ]
    let written = subs |> List.filter (fst >> function KPos _ -> true | KLab _ -> false) |> List.length
    // The labels that the pattern takes, also by a name at a position.
    let taken =
        [ for key, _ in subs do match key with KLab label -> yield label | KPos _ -> ()
          for name in names do yield! Option.toList name.Name ]
    let left = labels |> List.filter (fun label -> not (List.contains label taken))
    match subs |> List.tryFind (function KLab label, _ -> not (List.contains label labels) | _ -> false) with
    | Some(KLab label, q) -> Some q.Pos, $"'{constructor}' has no member '{label}'. It has {listed members}."
    | _ when positions = 0 && written > 0 && not left.IsEmpty ->
        // A pattern by position, where only members with labels are left.
        let label = left.Head
        None, $"The member '{label}' of '{constructor}' has a label, so write '{label}' or '{label} = ...'."
    | _ when written > positions && others.Positions.IsNone -> None, $"The pattern has more values than '{constructor}', which has {listed members}."
    | _ ->
        let missing = [ for label in left -> $"'{label}'" ]
        let what = if missing.IsEmpty then "values" else listed missing
        None, $"The pattern leaves out {what} of '{constructor}'. Write '..' for what it does not look at."

type Checker(algebra: Algebra, facts: Facts, faults: Faults) =
    // While inference repeats, only the final pass reports unreachable branches [4.11].
    let mutable final = true
    // A definition and a type parameter keep their identity when the checker visits them again.
    let parameterCache = Dictionary<Expr, Var list>(HashIdentity.Reference)
    let typeParameterCache = Dictionary<TypeX, Var list>(HashIdentity.Reference)
    let definitionCache = Dictionary<Stmt, Def>(HashIdentity.Reference)
    // The intersections and differences in the definitions that are being read, whose names have no types yet.
    let mutable isDefining = false
    let combined = List<TypeX * Ty>()

    let cached (cache: Dictionary<'k, 'v>) key (make: unit -> 'v) =
        match cache.TryGetValue key with
        | true, v -> v
        | _ ->
            let v = make ()
            cache[key] <- v
            v

    let show t = algebra.Show t
    let merge a b pos = algebra.Merge(a, b, Some pos)

    member _.Algebra = algebra
    member _.Facts = facts

    // ---- type syntax to types ----

    member x.Type(syntax: TypeX, env: Env) : Ty =
        let (TypeX(p, node)) = syntax
        match node with
        | TGroup t -> x.Type(t, env)
        | TLiteral value -> Constant value
        | TInsert _ -> failwith "Templates are expanded before type checking."
        | THole -> fail "4.10" p "'_' leaves a type argument of a function to be determined, so it is not a type."
        | TForeign name ->
            if (Interop.findType name).IsNone then fail "6.3" p $"The .NET type '{name}' was not found."
            Foreign name
        | TOr members ->
            Union(members |> List.collect (fun m -> match x.Type(m, env) with Union ys -> ys | y -> [ y ]))
        | TBoth(a, b)
        | TWithout(a, b) ->
            let a, b = x.Type(a, env), x.Type(b, env)
            let t = match node with TBoth _ -> Where([ a; b ], []) | _ -> Where([ a ], [ b ])
            // While definitions are read, the types that they name are not known yet.
            if isDefining then combined.Add((syntax, t)) else x.HasValues(syntax, t)
            t
        | TSet(elements, others) ->
            let sorted = elements |> List.sortBy fst
            let keys = List.map fst sorted
            let parts = [ for _, t in sorted -> x.Type(t, env) ]
            let further (t: TypeX option) = match t with Some t -> x.Type(t, env) | None -> if others.Any then Top else never
            openSet keys parts (further others.Positions) (further others.Labels) []
        | TNeeds(_, variables) ->
            let message =
                if variables.Length > 1 then "'..' can be used only once."
                else "Only items with a label can follow '..'."
            fail "3.8" p message
        // The input of a function type: its names and defaults belong to the branch [4.16].
        | TParameters(elements, others) ->
            x.Type(TypeX(p, TSet([ for key, _, _, t in elements -> key, t ], others)), env)
        | TName(name, arguments) ->
            match env.TryType name with
            | None -> fail "3.10" p $"The type '{name}' is not defined."
            | Some Unknown -> giveUp p
            | Some entry ->
                let expected =
                    match entry with
                    | Unknown
                    | Parameter _
                    | Builtin _ -> 0
                    | ArrayName -> 1
                    | Named d -> d.Params.Length - d.Captured
                let wrongCount () =
                    fail "4.2" p $"The type '{name}' takes {expected} type arguments, but {arguments.Length} were given."
                match entry with
                // A generic type without arguments is the type of a generic function, as when it is written in place.
                | Named d when arguments.IsEmpty && expected > 0 ->
                    let own = List.skip d.Captured d.Params
                    match d.Body with
                    | Some body -> x.Generalize(own, body, wrongCount)
                    | None -> wrongCount ()
                | _ when expected <> arguments.Length -> wrongCount ()
                | Unknown -> giveUp p
                | Builtin t -> t
                | Parameter v -> TVar(x.SetKind(v, TypeKind, p))
                | ArrayName -> ArrayOf(x.Type(arguments.Head, env))
                | Named d ->
                    // The definition of a name supplies the parameters that it takes from enclosing functions.
                    let captured =
                        match applied d with
                        | App(_, all) -> List.truncate d.Captured all
                        | _ -> []
                    let own = List.skip d.Captured d.Params
                    let solution = Map(List.zip own (x.TypeArguments(own, arguments, env)))
                    let given =
                        [ for v in own ->
                              match solution[v] with
                              | TypeArgument t -> t
                              | NeedArgument n -> Row n ]
                    App(d, captured @ given)
        | TFn arrows ->
            FunctionType(
                [],
                [ for a in arrows ->
                    let input = x.Type(a.Input, env)
                    let needs = x.Requirements(a, env, p)
                    { Input = input; Needs = needs; Output = x.Type(a.Output, env); Parameters = x.Declared(a.Input) } ])
        | TGeneric(names, body) ->
            let variables, t = x.Parameterized(syntax, names, body, env)
            x.Generalize(variables, t, fun () ->
                fail "4.2" p $"This type takes {variables.Length} type arguments, but none were given.")
        | TApply(target, arguments) ->
            // Arguments for a type that is written in place.
            let rec generic (TypeX(_, node) as t) =
                match node with
                | TGroup inner -> generic inner
                | TGeneric(names, body) -> Some(t, names, body)
                | _ -> None
            match generic target with
            | None ->
                let t = x.Type(target, env)
                match algebra.Kinds t with
                | [ FunctionType(parameters, arrows) ] when not parameters.IsEmpty ->
                    x.Instance(parameters, arrows, arguments, env, "4.2", p)
                | _ -> fail "4.2" p $"'{show t}' takes no type arguments."
            | Some(written, names, body) ->
                let variables, t = x.Parameterized(written, names, body, env)
                if variables.Length <> arguments.Length then
                    fail "4.2" p $"This type takes {variables.Length} type arguments, but {arguments.Length} were given."
                let solution = Map(List.zip variables (x.TypeArguments(variables, arguments, env)))
                algebra.Subst solution t

    /// Fails if a written intersection or difference has no values [4.1].
    member private _.HasValues(TypeX(p, node), t: Ty) =
        if algebra.IsEmpty t then
            let sets =
                match t with
                | Where([ a; b ], []) when [ a; b ] |> List.forall (fun t -> algebra.Kinds t |> List.exists (function Con(None, _, _) -> true | _ -> false)) ->
                    " A set type holds the sets with exactly its keys, unless it ends with '..'."
                | _ -> ""
            let what = match node with TBoth _ -> "intersection" | _ -> "difference"
            fail "4.1" p $"This {what} has no values.{sets} The type without values is 'Never'."

    /// The parameters of a generic type that is written in place, and the type that they are used in.
    member private x.Parameterized(syntax: TypeX, names: string list, body: TypeX, env: Env) : Var list * Ty =
        let inner = Env env
        let variables = cached typeParameterCache syntax (fun () -> List.map Var.Create names)
        List.iter2 (fun n v -> inner.Types[n] <- Parameter v) names variables
        let t = x.Type(body, inner)
        variables, t

    /// The type of a generic function: a function type with these parameters. Other types need their arguments.
    member private _.Generalize(parameters: Var list, body: Ty, otherwise: unit -> Ty) : Ty =
        if parameters.IsEmpty then body
        else
            match algebra.Kinds body with
            | [ FunctionType(bound, arrows) ] -> FunctionType(parameters @ bound, arrows)
            | _ -> otherwise ()

    /// Reads type arguments. An argument for a parameter that stands for needs is written like a list of needs.
    member private x.TypeArguments(parameters: Var list, arguments: TypeX list, env: Env) : Argument list =
        if parameters.Length <> arguments.Length then
            let (TypeX(p, _)) = arguments.Head
            fail "4.10" p $"There are {parameters.Length} type parameters, but {arguments.Length} arguments."
        [ for v, argument in List.zip parameters arguments ->
              let (TypeX(p, node)) = argument
              if v.Kind <> Some NeedKind then TypeArgument(x.Type(argument, env))
              else
                  let services, variables =
                      match node with
                      | TSet(elements, { Any = false; Positions = rest; Labels = None }) when elements |> List.forall (fun (k, _) -> k.IsKPos) ->
                          let variables =
                              match rest with
                              | None -> []
                              | Some(TypeX(_, TName(name, []))) -> [ name ]
                              | Some(TypeX(at, _)) ->
                                  fail "4.6" at "'..' stands before the name of a parameter for needs."
                          List.map snd elements, variables
                      | TNeeds(services, variables) -> services, variables
                      | _ -> fail "4.6" p $"The argument for '{v.Name}' is a list of needs, such as '(#Timer)'."
                  let arrow = { Input = argument; Needs = services; NeedVars = variables; Output = argument }
                  NeedArgument(x.Requirements(arrow, env, p)) ]

    /// The names and the keys that can be left out that the input of a written function type has [4.16].
    member private _.Declared(input: TypeX) : Parameter list =
        match input with
        | TypeX(_, TParameters(elements, _)) ->
            [ for key, name, optional, _ in List.sortBy (fun (key, _, _, _) -> key) elements do
                  if name.IsSome || optional then { Key = key; Name = name; Optional = optional } ]
        | _ -> []

    /// A generic function type with arguments for its parameters. Parameters that the compiler added stay generic.
    member private x.Instance
        (parameters: Var list, arrows: Signature list, arguments: TypeX list, env: Env, rule: string, p: Pos)
        : Ty =
        let declared = parameters |> List.filter (fun v -> not v.Added)
        let given =
            if arguments.Length = parameters.Length then parameters
            elif arguments.Length = declared.Length then declared
            else
                fail rule p $"There are {declared.Length} type parameters, but {arguments.Length} arguments."
        // A parameter for which '_' stands stays generic.
        let given, arguments =
            List.zip given arguments
            |> List.filter (fun (_, TypeX(_, node)) -> not node.IsTHole)
            |> List.unzip
        let given = List.zip given (x.TypeArguments(given, arguments, env))
        algebra.Study(parameters, arrows) |> ignore
        for v, argument in given do
            match argument with
            | NeedArgument need when rule = "4.10" -> algebra.Accepts(v, need)
            | _ -> ()
        let solution = Map given
        let rest = parameters |> List.filter (fun v -> not (solution.ContainsKey v))
        FunctionType(rest, arrows |> List.map (algebra.SubstArrow solution))

    member private _.SetKind(v: Var, kind: VarKind, p: Pos) : Var =                  // [4.6]
        match v.Kind with
        | Some k when k <> kind -> fail "4.6" p $"'{v.Name}' cannot be both a type and a set of requirements."
        | _ ->
            v.Kind <- Some kind
            v

    member private x.Requirements(a: Arrow, env: Env, p: Pos) : Need =
        let services = [ for s in a.Needs -> x.Service(s, env) ]
        if (services |> List.map fst |> List.distinct).Length < services.Length then
            fail "4.6" p "A service is listed twice."
        let variables =
            [ for name in a.NeedVars ->
                match env.TryType name with
                | Some(Parameter v) ->
                    x.SetKind(v, NeedKind, p)
                | _ -> fail "4.6" p $"'..{name}' is not a type parameter." ]
        needOf services (Set.ofList variables)

    member private x.Service(syntax: TypeX, env: Env) : Def * Ty =
        let (TypeX(p, _)) = syntax
        let t = x.Type(syntax, env)
        let members =
            match t with
            | App(d, _) when d.Body.IsNone -> [ Con(Some d, [], []) ]
            | _ -> algebra.Kinds t
        match members with
        | [ Con(Some d, _, _) ] -> d, t
        | _ -> fail "4.6" p $"'{show t}' is not a constructed type, so it cannot be a service."

    // ---- patterns ----

    /// Resolves the types and constructors in a pattern.
    member x.Resolve(source: Pattern, env: Env) : Pat =
        let (Pattern(p, node)) = source
        match node with
        | PDefault(inner, value) ->
            let resolved = x.Resolve(inner, env)
            match resolved.Shape with
            | Annotated(Some _, _) -> ()
            | _ -> fail "4.16" p "A default follows a name with a type, such as 'port : Int = 80'."
            let pattern = { resolved with Default = Some value }
            facts.Patterns[source] <- pattern
            pattern
        | _ ->
        let shape =
            match node with
            | PInsert _
            | PDefault _ -> failwith "Templates are expanded, and defaults are resolved, before this."
            | PName n -> Name n
            | PWild -> Wildcard
            | PLit l -> Literal l
            | PAnn(n, t) -> Annotated(n, x.Type(t, env))
            | PSet(subs, others) ->
                let subs = [ for k, q in subs -> k, x.Resolve(q, env) ]
                Fields(None, subs, others |> Others.map (fun q -> x.Resolve(q, env)))
            | PCon(name, inner) ->
                let definition =
                    match env.TryType name with
                    | Some(Named d) when d.IsNominal -> d
                    | Some Unknown -> giveUp p
                    | _ -> fail "3.10" p $"The constructor '{name}' is not defined."
                let (Pattern(_, innerNode)) = inner
                let subs, others =
                    match innerNode with
                    | PSet(subs, ({ Positions = None; Labels = None } as others)) ->
                        [ for k, q in subs -> k, x.Resolve(q, env) ], { Any = others.Any; Positions = None; Labels = None }
                    | PSet _ -> fail "4.8" p $"A value of '{name}' has fixed keys, so '..' cannot bind a name."
                    | _ -> failwith "A constructor pattern has no set pattern."
                let keys = subs |> List.map fst |> List.sort
                let expected =
                    match definition.Body with
                    | Some(Con(_, ks, _)) -> ks
                    | _ -> failwith "A constructed type has no set."
                // A name at a position of the pattern also takes the label of that name [3.8].
                let names =
                    [ for key, q in subs do
                          match key, x.NameOf q with
                          | KPos _, Some name -> yield { Key = key; Name = Some name; Optional = false }
                          | _ -> () ]
                if (arrange names keys { Any = others.Any; Positions = None; Labels = None } expected).IsNone then
                    let at, message = misfit name expected names subs others
                    fail "4.8" (defaultArg at p) message
                if subs |> List.exists (fun (_, q) -> q.Default.IsSome) then
                    fail "4.16" p "A constructed value has every key, so its pattern has no defaults."
                Fields(Some definition, subs, others)
        let parameters =
            match shape with
            | Fields(_, subs, others) ->
                [ for key, q in List.sortBy fst subs do
                      // '.. = x' takes every label that the pattern does not write, also those that are names in it.
                      let name = match key with KPos _ when others.Labels.IsNone -> x.NameOf q | _ -> None
                      if name.IsSome || q.Default.IsSome then
                          yield { Key = key; Name = name; Optional = q.Default.IsSome } ]
            | _ -> []
        let pattern = { Pos = p; Source = source; Shape = shape; Default = None; Parameters = parameters }
        facts.Patterns[source] <- pattern
        pattern

    /// Says, after the message of an unreachable branch, that the constructed type of its pattern has no values.
    member private x.Valueless(p: Pat) : string =
        match p.Shape with
        | Fields(Some d, _, _) when algebra.IsEmpty(TypeConstructors.applied d) ->
            match d.Body with
            | Some(Con(_, keys, parts)) ->
                match List.zip keys parts |> List.tryFind (snd >> algebra.IsEmpty) with
                | Some(key, part) ->
                    let name = match key with KLab label -> $"'{label}'" | KPos i -> $"value {i + 1}"
                    $" '{d.Name}' has no values: its {name} is {show part}, which has none."
                | None -> $" '{d.Name}' has no values."
            | _ -> ""
        // The head of a branch is the set of its arguments.
        | Fields(_, subs, _) -> subs |> List.map (snd >> x.Valueless) |> List.tryFind ((<>) "") |> Option.defaultValue ""
        | _ -> ""

    /// The name that a set can use for the position of a pattern.
    member private _.NameOf(p: Pat) : string option =
        match p.Shape with
        | Name n
        | Annotated(Some n, _) -> Some(Ast.parameterName (Regex.Replace(n, @"~[a-z][\w/]*|#\d+", "")))
        | _ -> None

    /// Resolves the patterns of the branches of a function. A position has one name in the whole function, so that
    /// which branch a call reaches does not depend on how the call gives its arguments [4.16].
    member private x.Branches(branches: Branch list, env: Env) : Pat list =
        let patterns = [ for branch in branches -> x.Resolve(branch.Pat, env) ]
        let named =
            [ for p in patterns do
                  for parameter in p.Parameters do
                      match parameter with
                      | { Key = KPos i; Name = Some name } -> yield i, name
                      | _ -> () ]
            |> List.distinct
        // Two names for one position, or one name for two, name neither.
        let names =
            named
            |> List.filter (fun (i, name) ->
                named |> List.forall (fun (j, other) -> (i = j) = (name = other))
                && patterns |> List.forall (fun p -> match p.Shape with Fields(_, _, { Labels = Some _ }) -> false | _ -> true))
            |> Map.ofList
        [ for branch, p in List.zip branches patterns ->
              match p.Shape with
              | Fields(_, subs, _) ->
                  let parameters =
                      [ for key, q in List.sortBy fst subs do
                            let name = match key with KPos i -> names.TryFind i | KLab _ -> None
                            if name.IsSome || q.Default.IsSome then
                                yield { Key = key; Name = name; Optional = q.Default.IsSome } ]
                  let named = { p with Parameters = parameters }
                  facts.Patterns[branch.Pat] <- named
                  named
              | _ -> p ]

    /// Determines the type of a pattern from the pattern alone [4.9].
    member private x.Intrinsic(p: Pat, expected: Ty option) : Ty =
        match p.Shape, expected with
        | Annotated(_, t), _ -> t
        | Literal l, _ -> Constant l
        | (Name _ | Wildcard), Some t -> t
        | Name n, None -> fail "4.9" p.Pos $"The type of '{n}' is unknown. Add a type annotation."
        | Wildcard, None -> fail "4.9" p.Pos "The type of this pattern is unknown. Add a type annotation."
        | Fields(d, subs, others), _ ->
            let keys, known, placed =
                match d with
                | Some d ->
                    match d.Body with
                    | Some(Con(_, ks, parts)) ->
                        // The keys of the pattern can differ from those of the constructor, which names place.
                        // A part is known unless it has a parameter that a use of the constructor determines.
                        let open' = set (List.skip d.Captured d.Params)
                        ks,
                        [ for t in parts -> if Set.intersect (typeVars t) open' |> Set.isEmpty then Some t else None ],
                        [ for case in x.CasesOf(p, Con(Some d, ks, parts)) do yield! x.SubsFor(p, case) ]
                    | _ -> failwith "A constructed type has no set."
                | None ->
                    let ks = subs |> List.map fst |> List.sort
                    ks, [ for _ in ks -> None ], subs
            let parts =
                List.map2 (fun k expected ->
                    let sub =
                        match placed |> List.tryFind (fun (j, _) -> j = k) with
                        | Some(_, q) -> q
                        | None -> { p with Shape = Wildcard }
                    x.Intrinsic(sub, expected)) keys known
            let further (q: Pat option) =
                match q with
                | None -> if others.Any then Top else never
                | Some { Shape = Annotated(_, t) } -> t
                | Some q -> fail "4.9" q.Pos "The type of the elements after '..' is unknown. Add a type annotation."
            if d.IsSome then Con(d, keys, parts) else algebra.OpenOf(keys, parts, further others.Positions, further others.Labels, [])

    /// Applies 'f' to each part whose key has a subpattern.
    member private _.EachSub(subs: (Key * Pat) list, keys: Key list, parts: Ty list, f: Pat -> Ty -> Ty) : Ty list =
        List.map2 (fun k part ->
            match subs |> List.tryFind (fun (j, _) -> j = k) with
            | Some(_, q) -> f q part
            | None -> part) keys parts

    /// How a set pattern takes the sets of a member of a type [3.8].
    member private _.CasesOf(p: Pat, m: Ty) : Case list =
        match p.Shape, m with
        | Fields(d, subs, others), (Con _ | Open _) when (match m with Con(e, _, _) -> e = d | _ -> d.IsNone) ->
            casesOf p.Parameters (subs |> List.map fst |> List.sort) (Others.map ignore others) m
        | _ -> []

    /// The subpatterns by the keys of the sets of a case. '..x' and '.. = x' apply their annotations to each value that they
    /// take.
    member private _.SubsFor(p: Pat, case: Case) : (Key * Pat) list =
        match p.Shape with
        | Fields(_, subs, others) ->
            [ for key, target in List.zip case.Keys case.Targets @ [ for label, target in case.Optional -> KLab label, Some target ] do
                  match target with
                  | None -> ()
                  | Some target ->
                      match subs |> List.tryFind (fun (j, _) -> j = target) with
                      | Some(_, q) ->
                          match key, target with
                          | KLab label, KPos _ -> facts.NoteLabel(q.Pos, label)
                          | _ -> ()
                          yield key, q
                      | None ->
                          for q in Option.toList (match key with KPos _ -> others.Positions | KLab _ -> others.Labels) do
                              yield key, { q with Shape = match q.Shape with Annotated(_, u) -> Annotated(None, u) | _ -> Wildcard } ]
        | _ -> []

    /// The types of the values of a member at the keys of a case.
    member private _.PartsOf(case: Case, m: Ty) : Ty list =
        match m with
        | Con(_, keys, parts) when keys = case.Keys -> parts
        | _ -> [ for key in case.Keys -> typeAt key m ]

    /// The sets of a type that a set pattern takes by their keys, as the pattern sees them: each value at the key that
    /// receives it, and beside them the values that only some of the sets have. 'isMatched' leaves out those whose values
    /// do not match.
    member private x.Views(p: Pat, t: Ty, isMatched: bool) : (Ty * (Key * Ty) list) list =
        [ for m in x.Shapes(p, t) do
              for case in x.CasesOf(p, m) do
                  if not isMatched || algebra.Meets(x.SetsOf(m, case), x.MatchedCase(p, m, case)) then
                      let keys, parts =
                          List.zip case.Targets (x.PartsOf(case, m))
                          |> List.choose (fun (target, part) -> target |> Option.map (fun key -> key, part))
                          |> List.sortBy fst
                          |> List.unzip
                      let sets =
                          match m with
                          | Con(d, _, _) -> Con(d, keys, parts)
                          | _ ->
                              let further isTaken key = if isTaken then furtherAt key m else never
                              let own = case.Absent @ List.map fst case.Optional
                              let optional = if case.Labels then optionalOf m |> List.filter (fun (label, _) -> not (List.contains label own)) else []
                              openSet keys parts (further case.Positions (KPos 0)) (further case.Labels (KLab "")) optional
                      sets, [ for label, target in case.Optional -> target, furtherAt (KLab label) m ] ]

    /// The sets of a member that belong to a case.
    member private x.SetsOf(m: Ty, case: Case) : Ty =
        algebra.SetOf(case, x.PartsOf(case, m), [ for label, _ in case.Optional -> furtherAt (KLab label) m ], m)

    /// The defaults of a pattern, each checked where the names before it are bound [4.16].
    member private x.Defaults(p: Pat, names: IDictionary<string, Ty>, env: Env) : Need =
        let inner = Env env
        let mutable need = noNeed
        let rec walk (p: Pat) =
            match p.Default, p.Shape with
            | Some value, Annotated(_, expected) ->
                let t, m = x.Expr(value, inner, Some expected)
                need <- merge need m (Ast.exprPos value)
                if not (algebra.Fits(t, expected)) then
                    fail "4.16" (Ast.exprPos value) $"The default is {show t}, which does not fit {show expected}."
            | _ -> ()
            match p.Shape with
            | Name n
            | Annotated(Some n, _) ->
                match names.TryGetValue n with
                | true, t -> inner.Names[n] <- t
                | _ -> ()
            | Fields(_, subs, others) -> for q in List.map snd subs @ Others.toList others do walk q
            | _ -> ()
        walk p
        need

    /// Determines the part of a type that a pattern is certain to match.
    member private x.Covers(p: Pat, t: Ty) : Ty =
        match p.Shape, t with
        | Literal l, _ -> if t = Constant l then t else never
        | Fields _, (Top | Data) -> never
        | Fields(_, subs, _), Con(d, keys, parts) ->
            Con(d, keys, x.EachSub(subs, keys, parts, fun q part -> x.Covers(q, part)))
        | Fields(_, subs, _), Open(keys, parts, positions, labels, optional) ->
            Open(keys, x.EachSub(subs, keys, parts, fun q part -> x.Covers(q, part)), positions, labels, optional)
        | _ -> t

    /// The set that a pattern can match when nothing is known about the kind of a value, such as one of type 'Any'.
    member private _.Widest(p: Pat) : Ty =                                           // [4.8]
        match p.Shape with
        | Fields(Some d, _, _) ->
            let keys, parts = algebra.Widest d
            Con(Some d, keys, parts)
        | Fields(None, subs, others) ->
            let keys = subs |> List.map fst |> List.sort
            let further (q: Pat option) = if others.Any || q.IsSome then Top else never
            openSet keys [ for _ in keys -> Top ] (further others.Positions) (further others.Labels) []
        | _ -> Top

    /// The members of a type that have a value, as a set pattern sees them.
    member private x.Shapes(p: Pat, t: Ty) : Ty list =
        algebra.Kinds t |> List.filter (algebra.IsEmpty >> not) |> List.collect (function
            | Top -> [ x.Widest p ]
            | Data -> algebra.Kinds(algebra.Both(x.Widest p, Data))
            | m -> [ m ])

    /// The set of the values in t that p matches, and of others that are not in t [4.7].
    member private x.Matched(p: Pat, t: Ty) : Ty =
        match p.Shape with
        | Name _
        | Wildcard -> t
        | Literal l -> Constant l
        | Annotated(_, u) -> u
        | Fields _ ->
            algebra.UnionOf
                [ for m in x.Shapes(p, t) do
                      let m = match m with TVar _ | Foreign _ -> x.Widest p | m -> m
                      for case in x.CasesOf(p, m) do x.MatchedCase(p, m, case) ]

    /// The same for the sets of a member that the pattern takes in one way.
    member private x.MatchedCase(p: Pat, m: Ty, case: Case) : Ty =
        let matched keys types = x.EachSub(x.SubsFor(p, case), keys, types, fun q part -> x.Matched(q, part))
        let optional = [ for label, _ in case.Optional -> KLab label ]
        let sets =
            match m, p.Shape with
            | Con(Some _, _, _), _ -> m
            | _, Fields(_, _, others) ->
                let positions = match others.Positions with Some { Shape = Annotated(_, u) } -> u | _ -> furtherAt (KPos 0) m
                match others.Labels with
                | Some { Shape = Annotated(_, u) } -> openSet [] [] positions u []
                | _ -> openSet [] [] positions (furtherAt (KLab "") m) (optionalOf m)
            | _ -> m
        algebra.SetOf(case, matched case.Keys (x.PartsOf(case, m)), matched optional [ for key in optional -> furtherAt key m ], sets)

    /// Whether some value in t matches p.
    member private x.CanMatch(p: Pat, t: Ty) : bool = algebra.Meets(t, x.Matched(p, t))

    /// Fails if a value of t does not show at run time whether it is in a type that p names [4.8].
    member private x.Distinguish(p: Pat, t: Ty) =
        match p.Shape with
        | Name _
        | Wildcard
        | Literal _ -> ()
        | Annotated(_, u) ->
            if not (algebra.IsTestable u) then
                for m in algebra.Members t do
                    if not (algebra.Fits(m, u)) && algebra.Meets(m, u) then
                        fail "4.8" p.Pos $"Whether {show m} is {show u} cannot be determined at run time."
        | Fields(_, subs, others) ->
            let views = x.Views(p, t, true)
            for key, q in subs do x.Distinguish(q, x.Column(key, views))
            for q, _, values in x.Collected(subs, others, views) do x.Distinguish(q, values)

    /// The values at a key of a pattern.
    member private _.Column(key: Key, views: (Ty * (Key * Ty) list) list) : Ty =
        algebra.UnionOf
            [ for sets, optional in views do
                  yield! Option.toList (partAt key sets)
                  for own, t in optional do if own = key then yield t ]

    /// What '..x' and '.. = x' bind, each with the set and with the values in it. Positions are counted from 0 again.
    member private _.Collected(subs: (Key * Pat) list, others: Others<Pat>, views: (Ty * (Key * Ty) list) list) : (Pat * Ty * Ty) list =
        let views = List.map fst views
        let first = positionCount (List.map fst subs)
        let labels = labelsOf (List.map fst subs)
        [ for q in Option.toList others.Positions do
              let further m = furtherAt (KPos 0) m
              let own m = positionsFrom first m |> List.filter ((<>) never) |> fun all -> if further m = never then all else List.take (all.Length - 1) all
              q,
              algebra.UnionOf [ for m in views -> let parts = own m in algebra.OpenOf(List.init parts.Length KPos, parts, further m, never, []) ],
              algebra.UnionOf [ for m in views do yield! own m; yield further m ]
          for q in Option.toList others.Labels do
              let found = [ for m in views -> labelsBeside labels m ]
              q,
              algebra.UnionOf
                  [ for own, optional, further in found ->
                        algebra.OpenOf([ for label, _ in own -> KLab label ], List.map snd own, never, further, optional) ],
              algebra.UnionOf [ for own, optional, further in found do yield! List.map snd (own @ optional); yield further ] ]

    /// Gives each name in a pattern its type [4.8].
    member private x.Bind(p: Pat, t: Ty, names: IDictionary<string, Ty>) =
        let bind (p: Pat) (name: string) (t: Ty) =
            names[name] <- t
            facts.Note(p.Pos, t)
        match p.Shape with
        | Name n -> bind p n t
        | Wildcard
        | Literal _ -> ()
        | Annotated(n, u) ->
            x.Distinguish(p, t)
            n |> Option.iter (fun n -> bind p n u)
        | Fields(_, subs, others) ->
            if x.Shapes(p, t) |> List.exists (function TVar _ -> true | _ -> false) && not (Ast.patNames p.Source).IsEmpty then
                fail "4.8" p.Pos "A value of a type parameter is opaque, so no name can be bound from it."
            let views = x.Views(p, t, true)
            for key, q in subs do x.Bind(q, x.Column(key, views), names)
            for q, set, values in x.Collected(subs, others, views) do
                match q.Shape with
                | Name n -> bind q n set
                | Annotated(n, u) ->
                    // 'u' is the type of each value.
                    x.Bind(q, values, Dictionary())
                    let isPositions = match others.Positions with Some r -> obj.ReferenceEquals(r, q) | None -> false
                    n |> Option.iter (fun n -> bind q n (if isPositions then algebra.OpenOf([], [], u, never, []) else algebra.OpenOf([], [], never, u, [])))
                | _ -> ()

    /// Records the values that can reach a pattern, for run-time type tests.
    member private x.Reaches(p: Pat, t: Ty) =
        match p.Shape with
        | Annotated _ ->
            match facts.Domains.TryGetValue p.Source with
            | true, set -> set.Add t |> ignore
            | _ -> facts.Domains[p.Source] <- HashSet<Ty>([ t ])
        | Fields(_, subs, others) ->
            // Also of the sets that another part of the pattern refuses, since the parts are tested one after the other.
            let views = x.Views(p, t, false)
            for key, q in subs do x.Reaches(q, x.Column(key, views))
            for q, _, values in x.Collected(subs, others, views) do x.Reaches(q, values)
        | _ -> ()

    /// Writes one value that is missing as a pattern.
    member private x.ShowMissing(t: Ty, depth: int) : string =
        let shown keys parts =
            List.map2 (fun k part ->
                let inner = x.ShowMissing(part, depth - 1)
                match k with
                | KLab l -> $"{l} = {inner}"
                | KPos _ -> inner) keys parts
        let members = algebra.Kinds t |> List.filter (algebra.IsEmpty >> not)
        match members |> List.tryFind (function Con _ | Open _ -> true | _ -> false) with
        | Some(Con(d, keys, parts)) when depth > 0 ->
            let body = shown keys parts |> String.concat ", "
            let name = match d with Some d -> d.Name | None -> ""
            $"{name}({body})"
        | Some(Open(keys, parts, positions, labels, _)) when depth > 0 ->
            let own, labeled = List.splitAt (positionCount keys) (shown keys parts)
            let body =
                if positions <> never && labels <> never then own @ labeled @ [ ".." ]
                elif labels = never then own @ [ ".._" ] @ labeled
                else labeled @ [ ".. = _" ]
            let body = String.concat ", " body
            $"({body})"
        | _ ->
            match members with
            | Constant _ as value :: _ -> show value
            | _ -> "_"

    // ---- functions ----

    member private x.Body(branch: Branch, bindings: Dictionary<string, Ty>, env: Env, hint: Ty option) : Outcome =
        let inner = Env env
        for pair in bindings do inner.Names[pair.Key] <- pair.Value
        let services =
            [ for name, t in branch.Services do
                  let definition, service = x.Service(t, env)
                  inner.Names[name] <- service
                  facts.Note((let (TypeX(at, _)) = t in at), service)
                  yield name, definition, service ]
        if (services |> List.map (fun (_, d, _) -> d) |> List.distinct).Length < services.Length then
            faults.Report("4.6", Ast.patPos branch.Pat, "A service is listed twice.")
        facts.Services[branch] <- [ for name, d, _ in services -> name, d ]
        let mutable need = needOf [ for _, d, t in services -> d, t ] Set.empty
        // A default can use the services of its branch, but no name that the pattern binds after it.
        let defaults = Env env
        for name, _, service in services do defaults.Names[name] <- service
        need <- merge need (x.Defaults(facts.Patterns[branch.Pat], bindings, defaults)) (Ast.patPos branch.Pat)
        match branch.Guard with
        | Some guard ->
            let t, m = x.Expr(guard, inner, None)
            need <- merge need m (Ast.exprPos guard)
            let boolean = match env.TryType "%Bool" with Some(Builtin b) -> b | _ -> failwith "Bool is not defined."
            if not (algebra.Fits(t, boolean)) then
                faults.Report("4.7", Ast.exprPos guard, $"A guard must be Bool, but this one is {show t}.")
        | None -> ()
        let written = branch.Result |> Option.map (fun t -> x.Type(t, env))
        let t, m = x.Expr(branch.Body, inner, (match written with Some w -> Some w | None -> hint))
        match written with
        | Some w when not (algebra.Fits(t, w)) ->
            faults.Report("4.12", Ast.exprPos branch.Body, $"The result is {show t}, which does not fit {show w}.{x.Grouping t}")
        | _ -> ()
        defaultArg written t, merge need m (Ast.exprPos branch.Body)

    /// Checks branches whose input type is known, and removes what each one handles [4.7].
    member private x.Cases(branches: Branch list, input: Ty, env: Env, hint: Ty option, pos: Pos) : Outcome =
        x.CasesOf(branches, input, env, hint, pos, None)

    /// The same for one of the branches of a function type. Those of the function that take none of its input belong to
    /// others, so 'reached' notes the ones that do.
    member private x.CasesOf(branches: Branch list, input: Ty, env: Env, hint: Ty option, pos: Pos, reached: HashSet<Branch> option) : Outcome =
        let mutable rest = input
        // A function can have very many branches with literals. They are removed together, and until then compared only with
        // each other.
        let literals = HashSet<Ty>()
        let remove () =
            if literals.Count > 0 then
                rest <- algebra.Without(rest, Union(List.ofSeq literals))
                literals.Clear()
        let outputs = List<Ty>()
        let mutable need = noNeed
        for branch, p in List.zip branches (x.Branches(branches, env)) do
            x.Reaches(p, input)
            let bindings = Dictionary<string, Ty>()
            let matched = x.Matched(p, rest)
            let isLiteral = Structure.isValue matched
            if not isLiteral then remove ()
            let isReached = not (literals.Contains matched) && algebra.Meets(rest, matched)
            if isReached then
                reached |> Option.iter (fun all -> all.Add branch |> ignore)
                x.Bind(p, rest, bindings)
            elif reached.IsNone then
                if final && not (algebra.IsEmpty input) then
                    faults.Report("4.7", p.Pos, $"This branch is unreachable.{x.Valueless p}{x.ArgumentGrouping input}")
                x.Bind(p, never, bindings)
            if isReached || reached.IsNone then
                let t, m = x.Body(branch, bindings, env, hint)
                outputs.Add t
                need <- merge need m pos
            if branch.Guard.IsNone then
                if isLiteral then literals.Add matched |> ignore else rest <- algebra.Without(rest, matched)
        remove ()
        if not (algebra.IsEmpty rest) then
            let hint = x.ArgumentGrouping rest
            faults.Report("4.7", pos, $"The patterns are not exhaustive. Missing: {x.ShowMissing(rest, 3)}.{hint}")
        algebra.UnionOf(List.ofSeq outputs), need

    /// A branch with this input and the names and defaults of its pattern.
    member private _.Signature(p: Pat, input: Ty) : Signature =
        { Input = input; Needs = noNeed; Output = never; Parameters = p.Parameters }

    /// The names and the defaults that a written function type promises must be those of the branches [4.16].
    member private _.Promises(a: Signature, patterns: Pat list) =
        for parameter in a.Parameters do
            let offers (p: Pat) = p.Parameters |> List.tryFind (fun q -> q.Key = parameter.Key)
            match parameter.Name with
            | Some name when not (patterns |> List.exists (fun p -> (offers p |> Option.bind (fun q -> q.Name)) = Some name)) ->
                let message = $"The type names a parameter '{name}', which no branch binds at that position."
                faults.Report("4.16", patterns.Head.Pos, message)
            | _ -> ()
            if parameter.Optional then
                for p in patterns do
                    match p.Shape with
                    | Fields(_, subs, _) when
                        subs |> List.exists (fun (key, q) -> key = parameter.Key && q.Default.IsNone)
                        ->
                        let message = "The type lets this argument be left out, but the branch has no default for it."
                        faults.Report("4.16", p.Pos, message)
                    | _ -> ()

    /// Determines the inputs from the patterns alone [4.9].
    member private x.Heads(branches: Branch list, env: Env) : (Pat * Ty * Ty) list =
        let result = List<Pat * Ty * Ty>()
        for branch, p in List.zip branches (x.Branches(branches, env)) do
            let t = x.Intrinsic(p, None)
            let certain = if branch.Guard.IsSome then never else x.Covers(p, t)
            // An earlier branch takes a set by its own defaults.
            let earlier = [ for q, _, c in result -> algebra.InputFor(x.Signature(q, c), t) ]
            if final && algebra.Fits(t, Union earlier) then
                faults.Report("4.7", p.Pos, $"This branch is unreachable.{x.Valueless p}")
            result.Add((p, t, certain))
        if result |> Seq.forall (fun (_, t, c) -> algebra.IsEmpty c && not (algebra.IsEmpty t)) then
            fail "4.7" branches.Head.BPos "No input is certain to be handled."
        let domain = algebra.UnionOf [ for _, t, _ in result -> t ]
        // A branch is chosen by testing the value, so what reaches a pattern must be told apart at run time [4.8].
        let mutable rest = domain
        for branch, (p, _, _) in Seq.zip branches result do
            x.Reaches(p, domain)
            x.Distinguish(p, rest)
            if branch.Guard.IsNone then rest <- algebra.Without(rest, x.Matched(p, rest))
        List.ofSeq result

    member private x.Function(e: Expr, env: Env, hint: Ty option, domainOnly: bool) : Ty =
        let names, branches =
            match e with
            | Expr(_, Fn(names, branches)) -> names, branches
            | _ -> invalidArg "e" "The expression is not a function."
        let pos = Ast.exprPos e
        let env = Env env
        let variables = cached parameterCache e (fun () -> List.map Var.Create names)
        List.iter2 (fun n v -> env.Types[n] <- Parameter v) names variables
        let expected =
            match hint with
            | Some h -> algebra.Kinds h |> List.choose (function FunctionType(parameters, arrows) -> Some(parameters, arrows) | _ -> None)
            | None -> []
        match expected with
        // From outside [4.9].
        | [ parameters, arrows ] when variables.IsEmpty && not (arrows |> List.exists (fun a -> hasFlexible a.Input)) ->
            algebra.Study(parameters, arrows) |> ignore
            if arrows |> List.exists (fun a -> not a.Parameters.IsEmpty) then
                let patterns = x.Branches(branches, env)
                for a in arrows do x.Promises(a, patterns)
            let reached = if arrows.Length > 1 then Some(HashSet<Branch>(HashIdentity.Reference)) else None
            let signatures =
                [ for a in arrows ->
                    let t, n =
                        if domainOnly then never, noNeed
                        else
                            let hint = if hasFlexible a.Output then None else Some a.Output
                            x.CasesOf(branches, a.Input, env, hint, pos, reached)
                    { a with Needs = n; Output = t } ]
            for all in Option.toList reached do
                if final && not domainOnly && not (arrows |> List.forall (fun a -> algebra.IsEmpty a.Input)) then
                    for branch in branches do
                        if not (all.Contains branch) then faults.Report("4.7", Ast.patPos branch.Pat, "This branch is unreachable.")
            FunctionType([], signatures)
        | _ ->
            let heads = x.Heads(branches, env)
            let result (branch: Branch) = match branch.Result with Some t -> x.Type(t, env) | None -> never
            let written = [ for branch, (p, t, _) in List.zip branches heads -> { x.Signature(p, t) with Output = result branch } ]
            algebra.Study(variables, written) |> ignore
            let bodies =
                [ for branch, (p, t, _) in List.zip branches heads ->
                    // Before the first round, only a written result is known [4.11].
                    if domainOnly then
                        match branch.Result with
                        | Some written -> x.Type(written, env), noNeed
                        | None -> never, noNeed
                    else
                        let bindings = Dictionary<string, Ty>()
                        x.Bind(p, t, bindings)
                        x.Body(branch, bindings, env, None) ]
            let heads = Array.ofList heads
            let bodies = Array.ofList bodies
            let arrows =
                [ for j in 0 .. heads.Length - 1 do
                      let _, _, certain = heads[j]
                      if not (algebra.IsEmpty certain) then
                          let p, _, _ = heads[j]
                          let hits =
                              [ for i in 0..j do
                                    let q, t, _ = heads[i]
                                    if algebra.Takes(x.Signature(q, t), certain) then yield bodies[i] ]
                          let need = hits |> List.fold (fun acc (_, n) -> merge acc n pos) noNeed
                          yield
                              { x.Signature(p, certain) with
                                  Needs = need
                                  Output = algebra.UnionOf(List.map fst hits) } ]
            FunctionType(variables, algebra.Simplify(algebra.JoinArrows arrows))

    /// Replaces the literal types in the results of a function with their base types.
    member private _.WidenOutputs(t: Ty) : Ty =
        match t with
        | FunctionType(bound, arrows) ->
            FunctionType(bound, [ for a in arrows -> { a with Output = algebra.Widen(a.Output, true) } ])
        | _ -> t

    // ---- expressions ----

    /// Returns the type and the requirements of an expression. The hint is the type that the context expects [4.9].
    member x.Expr(e: Expr, env: Env, hint: Ty option) : Outcome =
        try x.Visit(e, env, hint)
        with
        | CompileError(rule, message, pos) when faults.Collects ->
            faults.Add(rule, message, Some(defaultArg pos (Ast.exprPos e)))
            never, noNeed
        | CompileError(rule, message, None) -> raise (CompileError(rule, message, Some(Ast.exprPos e)))

    member private x.Visit(e: Expr, env: Env, hint: Ty option) : Outcome =
        let (Expr(pos, node)) = e
        match node with
        | Lit l -> Constant l, noNeed
        | Var n ->
            match env.TryName n with
            | Some t ->
                facts.Note(pos, t)
                t, noNeed
            | None when n = "#Foreign" ->
                fail "5.1" pos "Only the host makes a '#Foreign'. A function that needs one says so with '<- (foreign : #Foreign)'."
            | None -> fail "3.10" pos $"The name '{n}' is not defined."
        | Fn _ -> x.Function(e, env, hint, false), noNeed
        | Block(statements, last) ->
            let _, t, need = x.Block(statements, Some last, env, hint)
            t.Value, need
        | Instantiate(target, arguments) ->                                           // [4.10]
            let t, need = x.Expr(target, env, None)
            match algebra.Kinds t with
            | [ FunctionType(parameters, arrows) ] when not parameters.IsEmpty ->
                x.Instance(parameters, arrows, arguments, env, "4.10", pos), need
            | _ -> fail "4.10" pos $"{show t} has no type parameters."
        | Get(target, key) ->                                                         // [4.13]
            let t, need = x.Expr(target, env, None)
            facts.Note(pos, t)
            let parts =
                [ for m in algebra.Kinds t do
                      x.Reads(m, pos)
                      if not (algebra.IsEmpty m) then
                          match partAt key m with
                          | Some t -> yield t
                          | None ->
                              let name = match key with KLab l -> l | KPos i -> string i
                              fail "4.13" pos $"{show m} has no key '{name}'." ]
            algebra.UnionOf parts, need
        | Set items ->
            let shape =
                match hint with
                | Some h ->
                    match algebra.Kinds h |> List.filter (function Con(None, _, _) | Open _ -> true | _ -> false) with
                    | [ one ] -> Some one
                    | _ -> None
                | None -> None
            let expected (key: Key) =
                match shape, key with
                | Some m, _ when typeAt key m <> never -> Some(typeAt key m)
                | _ -> None
            let mutable need = noNeed
            let mutable position = 0
            let types =
                [ for item in items ->
                    let inner, key, spread =
                        match item with
                        | Elem inner ->
                            position <- position + 1
                            inner, KPos(position - 1), false
                        | Field(l, inner) -> inner, KLab l, false
                        | Spread inner -> inner, KPos position, true
                    let t, m = x.Expr(inner, env, (if spread then None else expected key))
                    need <- merge need m (Ast.exprPos inner)
                    t ]
            x.Build(items, types), need
        | Give(body, services) -> x.Give(body, services, env, hint, pos)
        | Call(f, argument) -> x.Invoke(f, argument, env, hint, pos)
        | External(method', isPure, constructors) -> x.ForeignMethod(e, method', isPure, constructors, env, pos), noNeed
        | Bind(method', functions, constructors) -> x.BindFunctions(e, method', functions, constructors, env, pos), noNeed
        | Quote _
        | Unquote _
        | Macro _ -> failwith "Macros are expanded before type checking."

    /// Reports a use of the keys of a nominal type that keeps them to its module [3.14].
    member private _.Reads(t: Ty, pos: Pos) : unit =
        match t with
        | Con(Some d, _, _) when d.Hidden >= 0 && d.Hidden <> pos.File ->
            fail "3.14" pos $"Only the module that defines '{d.Name}' can use its keys, because it does not export the constructor '{d.Name}(..)'."
        | _ -> ()

    /// Records the keys of a value that is spread, for 'Facts.Spreads'.
    member private _.NoteSpread(inner: Expr, t: Ty) =
        let keysOf (m: Ty) =
            match m with
            | Con(_, keys, _) -> Some keys
            | Open(keys, _, positions, labels, []) when positions = never && labels = never -> Some keys
            | _ -> None
        match algebra.Kinds t |> List.map keysOf |> List.distinct with
        // Nothing is known of a value that cannot be.
        | [] -> ()
        | found ->
            let keys =
                match found with
                | [ one ] -> Option.map List.sort one
                | _ -> None
            facts.Spreads[inner] <-
                match facts.Spreads.TryGetValue inner with
                | true, before when before <> keys -> None
                | _ -> keys

    /// Builds the type of a set from the types of its items [4.13].
    member private x.Build(items: Item list, types: Ty list) : Ty =
        // A value takes the next position. After a number of positions that is not known, it is one of the further ones.
        let place (t: Ty) (row: Row) =
            match row.Positions with
            | Some further -> { row with Positions = Some(algebra.UnionOf [ further; t ]) }
            | None -> { row with Values = row.Values.Add(KPos row.Next, t); Next = row.Next + 1 }
        let mutable rows = [ { Values = Map.empty; Next = 0; Positions = None; Labels = never; Optional = Map.empty; IsEmpty = false } ]
        for item, t in List.zip items types do
            rows <-
                [ for row in rows do
                      match item with
                      | Elem _ -> place t row
                      | Field(l, _) -> { row with Values = row.Values.Add(KLab l, t) }
                      | Spread inner ->
                          x.NoteSpread(inner, t)
                          for m in algebra.Kinds t do
                              x.Reads(m, Ast.exprPos inner)
                              let own, positions =
                                  match m with
                                  | Con(_, keys, parts)
                                  | Open(keys, parts, _, _, _) -> List.zip keys parts, furtherAt (KPos 0) m
                                  | ArrayOf element -> [], element
                                  | _ -> fail "4.13" (Ast.exprPos inner) $"{show m} is not a set or an array, so it cannot be spread."
                              // A label that 'm' may have can take the place of one before it.
                              let orElse (key: Key) (old: Ty) =
                                  match key, furtherAt key m with
                                  | KPos _, _
                                  | _, Union [] -> old
                                  | _, t -> algebra.UnionOf [ old; t ]
                              let optional = List.ofSeq row.Optional.Keys @ List.map fst (optionalOf m) |> List.distinct
                              let before label = row.Optional.TryFind label |> Option.defaultValue row.Labels
                              let mutable row =
                                  { row with
                                      Values = row.Values |> Map.map orElse
                                      Optional = Map [ for label in optional -> label, orElse (KLab label) (before label) ]
                                      Labels = orElse (KLab "") row.Labels }
                              for key, value in own do
                                  row <- if key.IsKPos then place value row else { row with Values = row.Values.Add(key, value) }
                              { row with
                                  Positions = if positions = never then row.Positions else Some(algebra.UnionOf(positions :: Option.toList row.Positions))
                                  IsEmpty = row.IsEmpty || algebra.IsEmpty m } ]
        let results =
            [ for row in rows ->
                if row.IsEmpty || row.Values |> Map.exists (fun _ v -> algebra.IsEmpty v) then never
                else
                    let keys, parts = row.Values |> Map.toList |> List.unzip
                    algebra.OpenOf(keys, parts, defaultArg row.Positions never, row.Labels, Map.toList row.Optional) ]
        match results with
        | [ one ] when one <> never -> one
        | _ -> algebra.UnionOf results

    member private x.Give(body: Expr, services: Expr, env: Env, hint: Ty option, pos: Pos) : Outcome =   // [4.14]
        let t, need = x.Expr(body, env, hint)
        let given, givenNeed = x.Expr(services, env, None)
        let at = Ast.exprPos services
        let parts =
            match algebra.Kinds given with
            // A service with an error, which is reported.
            | [] -> giveUp at
            | [ Con(None, keys, parts) ] when keys |> List.forall (function KPos _ -> true | _ -> false) -> parts
            | _ -> fail "4.14" at $"The right side of '<-' must be a list of services, but it is {show given}."
        let have = Dictionary<Def, Ty>()
        for part in parts do
            match algebra.Kinds part with
            | [ Con(Some d, _, _) ] ->
                if have.ContainsKey d then fail "4.14" at $"'{d.Name}' is provided twice."
                have[d] <- part
            | _ -> fail "4.14" at $"{show part} is not a service."
        let required = dict need.Services
        for pair in have do
            let listed, expected = required.TryGetValue pair.Key
            if listed && not (algebra.Fits(pair.Value, expected)) then
                fail "4.14" at $"{show expected} is required, but {show pair.Value} is provided."
            if need.Variables |> Set.exists (fun v -> not (v.Lacks.Contains pair.Key)) then
                if not listed then
                    fail "4.14" at $"'..N' may already contain '{pair.Key.Name}'. State that in the type."
                // Services of one constructor can differ in their type arguments, such as '#Fail[A]' and '#Fail[B]'.
                elif not pair.Key.Params.IsEmpty then
                    fail "4.14" at $"'..N' may contain another '{pair.Key.Name}', which {show pair.Value} does not answer. \
                                     State the service in the type of the function that has '..N', such as \
                                     '(..N, {pair.Key.Name}[E])', or keep the function's services with 'bound'."
        let remaining = needOf (need.Services |> List.filter (fun (d, _) -> not (have.ContainsKey d))) need.Variables
        t, merge remaining givenNeed pos

    /// Why the values of a type are not data, or not all of them [4.1].
    member private _.NotData(t: Ty) : string =
        match algebra.NotData t with
        | Some(FunctionType _ as f) when f = t -> " A function is not data."
        | Some(FunctionType _ as f) -> $" The function {show f} in it is not data."
        | Some(TVar v) -> $" '{v.Name}' can stand for functions, which are not data. Write '{v.Name} & Data'."
        | Some(Foreign name) -> $" An object of the .NET type '{name}' is not data."
        | Some Top -> " 'Any' has functions, which are not data."
        | _ -> ""

    /// Which argument has the wrong type, or otherwise what else is wrong with the arguments, if the function has one
    /// branch. 'parts' are the types of the arguments at 'keys'.
    member private x.Mismatch(f: Ty, keys: Key list, parts: Ty list) : Result<Key * string, string> =
        // Whether a type says what it is without a type parameter, whose argument is not known here.
        let rec concrete (t: Ty) =
            match t with
            | TVar _ -> false
            | Con(_, _, xs)
            | App(_, xs)
            | Union xs -> List.forall concrete xs
            | Open(_, xs, positions, labels, optional) -> List.forall concrete (positions :: labels :: List.map snd optional @ xs)
            | Where(inside, outside) -> List.forall concrete (inside @ outside)
            | ArrayOf element -> concrete element
            | FunctionType(_, arrows) -> arrows |> List.forall (fun a -> concrete a.Input && concrete a.Output)
            | Row need -> need.Variables.IsEmpty && need.Services |> List.forall (snd >> concrete)
            | Top
            | Data
            | Atom _
            | Constant _
            | Foreign _ -> true
        match algebra.Kinds f with
        | [ FunctionType(variables, [ a ]) ] ->
            match a.Input with
            | Con(None, wanted, _)
            | Open(wanted, _, _, _, _) ->
                let takes key = if furtherAt key a.Input = never then None else Some()
                let others = { Any = false; Positions = takes (KPos 0); Labels = takes (KLab "") }
                let parameter key = a.Parameters |> List.tryFind (fun p -> p.Key = key)
                let described key =
                    match key, parameter key with
                    | KLab label, _ -> $"'{label}'"
                    | KPos _, Some { Name = Some name } -> $"'{name}'"
                    | KPos i, _ -> $"Argument {i + 1}"
                let unknown =
                    labelsOf keys
                    |> List.tryFind (fun label ->
                        others.Labels.IsNone
                        && not (List.contains (KLab label) wanted)
                        && not (a.Parameters |> List.exists (fun p -> p.Name = Some label)))
                // Where the arguments go if every parameter could be left out.
                let lenient =
                    [ for key in wanted ->
                          match parameter key with
                          | Some p -> { p with Optional = true }
                          | None -> { Key = key; Name = None; Optional = true } ]
                match unknown, arrange lenient wanted others keys with
                | Some label, _ -> Error $" There is no parameter '{label}'."
                | None, None ->
                    // An argument by position, where only parameters with labels are left.
                    let isLabeled key = match key with KLab _ -> true | KPos _ -> false
                    let left =
                        [ for p in a.Parameters -> p.Key ] @ wanted
                        |> List.tryPick (function KLab label when not (List.contains (KLab label) keys) -> Some label | _ -> None)
                    match left with
                    | Some label when not (List.forall isLabeled keys) ->
                        Error $" The parameter '{label}' has a label, so write '{label} = ...'."
                    | _ -> Error " There are more arguments than parameters."
                | None, Some placed ->
                    let received = set [ for _, target in placed do yield! Option.toList target ]
                    let missing =
                        wanted
                        |> List.tryFind (fun key ->
                            not (received.Contains key)
                            && not (parameter key |> Option.exists (fun p -> p.Optional)))
                    // Whether a parameter, or what a function that is one returns, has to be data.
                    let rec asks (t: Ty) =
                        match t with
                        | Data -> true
                        | Con(None, _, xs)
                        | App(_, xs)
                        | Union xs
                        | Where(xs, _) -> List.exists asks xs
                        | ArrayOf element -> asks element
                        | FunctionType(_, arrows) -> arrows |> List.exists (fun a -> asks a.Output)
                        | _ -> false
                    // Says how an argument differs from the type of its parameter.
                    let different key expected part =
                        // A function whose service the parameter provides as another type, such as a handler that can
                        // raise more than the server answers.
                        let service =
                            match algebra.Kinds expected, algebra.Kinds part with
                            | [ FunctionType(_, [ expected ]) ], [ FunctionType(_, [ actual ]) ] ->
                                actual.Needs.Services
                                |> List.tryPick (fun (d, needed) ->
                                    expected.Needs.Services
                                    |> List.tryFind (fst >> (=) d)
                                    |> Option.filter (fun (_, provided) ->
                                        concrete provided && not (algebra.Fits(provided, needed)))
                                    |> Option.map (fun (_, provided) ->
                                        let advice =
                                            if d.Name <> "#Fail" then ""
                                            else " Handle the other failures in the function, such as with 'catch'."
                                        $"{described key} needs {show needed}, but it is called with \
                                          {show provided}.{advice}"))
                            | _ -> None
                        let written = typeAt key a.Input
                        let given =
                            match algebra.Kinds written, algebra.Kinds part with
                            | [ FunctionType _ ], [ FunctionType([], arrows) ] -> algebra.UnionOf [ for a in arrows -> a.Output ]
                            | _ -> part
                        match service, (if asks written then algebra.NotData given else None) with
                        | Some message, _ -> message
                        // The type that follows for the parameter would say nothing, because it is empty.
                        | _, Some _ -> $"{described key} must be {show written}, but it is {show part}.{x.NotData given}"
                        // Such a parameter is most often one of a generic type whose argument nothing determined.
                        | _ when expected = never ->
                            $"{described key} must be Never, but it is {show part}. No value is a Never: a type argument \
                              that nothing determines becomes one, so write it, as in 'queues.unbounded[String]()'."
                        | _ -> $"{described key} must be {show expected}, but it is {show part}."
                    // The first argument that does not fit what those before it have determined.
                    let wrong () =
                        let bounds = Bounds(algebra, variables, algebra.Study(variables, [ a ]))
                        let input = (bounds.Instantiate a).Input
                        let given = List.zip placed parts |> List.map (fun ((_, target), part) -> target.Value, part)
                        List.zip keys given
                        |> List.indexed
                        |> List.tryPick (fun (i, (own, (key, part))) ->
                            let wanted = typeAt key input
                            let before = algebra.Subst (bounds.Known()) wanted
                            bounds.Flow(part, wanted)
                            let after = algebra.Subst (bounds.Known()) wanted
                            bounds.Settle wanted
                            let solution = bounds.All()
                            let fits (key, part) = algebra.Fits(part, algebra.Subst solution (typeAt key input))
                            if not (fits (key, part)) then Some(own, different key after part)
                            elif not (List.forall fits (List.take i given)) then Some(own, different key before part)
                            else None)
                    match missing with
                    | Some key -> Error $" {described key} has no argument."
                    | None ->
                        // Types that contradict each other have no solution to show.
                        match (try wrong () with CompileError _ -> None) with
                        | Some found -> Ok found
                        | None -> Error ""
            | _ -> Error ""
        | _ -> Error ""

    /// What a function with one branch does not take of arguments whose keys are not all known.
    member private _.Unknown(f: Ty, given: Ty) : string =
        match algebra.Kinds f with
        | [ FunctionType(_, [ a ]) ] ->
            let lacks key = furtherAt key given <> never && furtherAt key a.Input = never
            let names = [ for p in a.Parameters do if p.Key.IsKPos then yield! Option.toList p.Name ]
            if lacks (KLab "") then " The argument can have labels that the function does not take."
            elif lacks (KPos 0) then " The argument can have more positions than the function takes."
            elif furtherAt (KLab "") given = never then ""
            else
                // The parameters with labels that the argument need not have, or need not have with values that fit.
                let uncertain =
                    [ for key in (match a.Input with Con(_, keys, _) | Open(keys, _, _, _, _) -> keys | _ -> []) do
                          match key, partAt key given with
                          | KLab label, None -> yield label, key, furtherAt key given
                          | _ -> () ]
                let isOptional key = a.Parameters |> List.exists (fun p -> p.Key = key && p.Optional)
                let missing = uncertain |> List.tryPick (fun (label, key, _) -> if isOptional key then None else Some label)
                let different =
                    uncertain |> List.tryPick (fun (label, key, t) ->
                        let wanted = typeAt key a.Input
                        if algebra.Fits(t, wanted) then None else Some(label, t, wanted))
                match missing, different, names |> List.tryFind (fun name -> (partAt (KLab name) given).IsNone) with
                | Some label, _, _ -> $" The argument can lack the label '{label}'."
                | _, Some(label, t, wanted), _ -> $" '{label}' must be {show wanted}, but the argument can have it as {show t}."
                | _, _, Some name -> $" The argument can have the label '{name}' as well, which is the name of a parameter."
                | _ -> ""
        | _ -> ""

    /// The place of the argument at a key, or that of all arguments if a spread item hides it.
    member private _.PlaceOf(argument: Expr, key: Key) : Pos =
        match argument with
        | Expr(_, Set items) when not (items |> List.exists (function Spread _ -> true | _ -> false)) ->
            let positions = [ for item in items do match item with Elem e -> yield e | _ -> () ]
            let found =
                match key with
                | KPos i -> List.tryItem i positions
                | KLab label -> items |> List.tryPick (function Field(l, e) when l = label -> Some e | _ -> None)
            Ast.exprPos (defaultArg found argument)
        | _ -> Ast.exprPos argument

    /// What to add to a mismatch in which a value in parentheses takes the place of the value itself.
    member private _.Grouping(found: Ty) =
        let wraps (t: Ty) =
            match t with
            | Con(None, [ KPos 0 ], _) -> true
            | _ -> false
        if algebra.Kinds found |> List.exists wraps then " Note that '( )' makes a set; group with '{ }'."
        else ""

    /// As 'Grouping', for the values in the input of a function.
    member private x.ArgumentGrouping(input: Ty) =
        algebra.Kinds input
        |> List.collect (function Con(None, _, parts) -> parts | _ -> [])
        |> List.map x.Grouping
        |> List.tryFind ((<>) "")
        |> Option.defaultValue ""

    member private x.Invoke(f: Expr, argument: Expr, env: Env, hint: Ty option, pos: Pos) : Outcome =    // [4.5] [4.9] [4.10]
        match f with
        // A function that is written in place takes the type of the argument as its expected input.
        | Expr(fpos, Fn([], branches)) ->
            let q, need = x.Expr(argument, env, None)
            let t, m = x.Cases(branches, q, env, hint, fpos)
            // Without an argument, the function is not called.
            if algebra.IsEmpty q then never, need else t, merge need m pos
        | _ ->
            let ft, need = x.Expr(f, env, None)
            let functions = algebra.Kinds ft |> List.filter (algebra.IsEmpty >> not)
            for m in functions do
                match m with
                | FunctionType _ -> ()
                | _ -> fail "4.5" (Ast.exprPos f) $"{show m} is not a function."
            let input, argumentNeed = x.Arguments(argument, functions, env)
            let mutable need = merge need argumentNeed pos
            // Values that can have no common value are never equal, so comparing them is a mistake. Whether two functions are
            // equal, nothing can say [4.15].
            match f, algebra.Kinds input with
            | Expr(_, Var("==" | "!=" as operator)), [ Con(None, _, [ a; b ]) ] when final ->
                if not (algebra.IsEmpty a || algebra.IsEmpty b || algebra.Meets(a, b)) then
                    let hint = x.Grouping a + x.Grouping b
                    fail "4.15" pos $"'{operator}' compares {show a} and {show b}, which have no common value.{hint}"
                if not (algebra.Fits(a, Data) || algebra.Fits(b, Data)) then
                    fail "4.15" pos $"'{operator}' compares {show a} and {show b}, of which neither is data.{x.NotData a}"
            | _ -> ()
            let given = algebra.Kinds input
            let keys, parts = match given with [ Con(None, keys, parts) ] -> keys, parts | _ -> [], []
            let outputs =
                [ for g in functions ->
                    match algebra.Apply(g, input) with
                    | None ->
                        let hint = parts |> List.map x.Grouping |> List.tryFind ((<>) "") |> Option.defaultValue ""
                        let mismatch =
                            match given with
                            | [ Open _ as spread ] -> Error(x.Unknown(g, spread))
                            | _ -> x.Mismatch(g, keys, parts)
                        match mismatch with
                        | Ok(key, message) -> fail "4.5" (x.PlaceOf(argument, key)) (message + hint)
                        | Error why -> fail "4.5" pos $"The argument is {show input}, but the function is {show g}.{why}{hint}"
                    | Some(output, m) ->
                        need <- merge need m pos
                        output ]
            algebra.UnionOf outputs, need

    member private x.Arguments(argument: Expr, functions: Ty list, env: Env) : Outcome =
        let items =
            match argument with
            | Expr(_, Set items) -> Array.ofList items
            | _ -> failwith "A call argument is not a set."
        let pos = Ast.exprPos argument
        let inner i =
            match items[i] with
            | Elem e
            | Field(_, e)
            | Spread e -> e
        let types: Ty option[] = Array.create items.Length None
        let needs = Array.create items.Length noNeed
        let bounds, inputs =
            match functions with
            | [ FunctionType(parameters, arrows) ] ->
                let bounds = Bounds(algebra, parameters, algebra.Study(parameters, arrows))
                bounds, [ for a in arrows -> bounds.Instantiate a ]
            | _ -> Bounds(algebra, [], Set.empty), []
        let visit i hint =
            let t, m = x.Expr(inner i, env, hint)
            types[i] <- Some t
            needs[i] <- m
        let isSpread i = match items[i] with Spread _ -> true | _ -> false
        for i in 0 .. items.Length - 1 do
            if isSpread i then visit i None
        // The key of item i, counting the elements of earlier spread values.
        let keyOf i =
            let mutable position = 0
            let mutable known = true
            for j in 0 .. i - 1 do
                match items[j] with
                | Elem _ -> position <- position + 1
                | Spread _ ->
                    let counts =
                        algebra.Kinds types[j].Value
                        |> List.choose (function
                            | Con(_, keys, _) -> Some(keys |> List.filter (function KPos _ -> true | _ -> false) |> List.length)
                            | _ -> None)
                        |> List.distinct
                    match counts with
                    | [ n ] -> position <- position + n
                    | _ -> known <- false
                | Field _ -> ()
            match items[i] with
            | Field(l, _) -> Some(KLab l)
            | _ when not known -> None
            | _ -> Some(KPos position)
        let keys = [| for i in 0 .. items.Length - 1 -> if isSpread i then None else keyOf i |]
        // A branch with names or defaults takes these items at keys of its own [4.16].
        let inputs =
            let given =
                if keys |> Array.forall Option.isSome then
                    let sorted = [ for k in keys -> k.Value ] |> List.distinct |> List.sort
                    Some(Con(None, sorted, [ for _ in sorted -> never ]))
                else None
            [ for a in inputs do
                  match given with
                  | Some given when not a.Parameters.IsEmpty -> yield! algebra.Accepted(a, given)
                  | _ -> yield a.Input ]
        // Whether the arguments that are typed so far can have the types of an input. One without a value, such as one that
        // has an error, can have any.
        let compatible (input: Ty) =
            Array.forall2 (fun (t: Ty option) (k: Key option) ->
                match t, k with
                | Some t, Some k -> algebra.IsEmpty t || algebra.Meets(t, typeAt k input)
                | _ -> true) types keys
        // What item i is expected to be. This is known only when one branch remains.
        let expected i =
            let anySpread = Seq.exists isSpread (seq { 0 .. items.Length - 1 })
            let candidates =
                [ for input in inputs do
                      for m in algebra.Kinds input do
                          match m with
                          | Con(_, ks, _) ->
                              let present = keys |> Array.forall (function Some k -> List.contains k ks | None -> true)
                              let count = items.Length = ks.Length || anySpread
                              if present && count && compatible m then yield fun k -> partAt k m
                          | Open(ks, _, _, _, _) ->
                              let known = [ for k in keys do yield! Option.toList k ]
                              let present =
                                  known |> List.forall (fun k -> List.contains k ks || furtherAt k m <> never)
                                  && (anySpread || ks |> List.forall (fun k -> List.contains k known))
                              if present && compatible m then yield fun k -> Some(typeAt k m)
                          | _ -> () ]
            match candidates, keys[i] with
            | [ part ], Some k -> part k
            | _ -> None
        let flow i (hint: Ty option) =
            hint |> Option.iter (fun h -> bounds.Flow(types[i].Value, h))
        // Reports the argument because of which nothing says what a function among the others receives.
        let blame () =
            match functions with
            | [ f ] when keys |> Array.forall Option.isSome ->
                let given = Array.zip keys types |> Array.map (fun (k, t) -> k.Value, defaultArg t never) |> Array.sortBy fst
                match x.Mismatch(f, [ for key, _ in given -> key ], [ for _, part in given -> part ]) with
                | Ok(key, message) -> fail "4.5" (x.PlaceOf(argument, key)) message
                | Error _ -> ()
            | _ -> ()
        let late = List<int>()
        for i in 0 .. items.Length - 1 do
            if not (isSpread i) then
                let hint =
                    if functions.IsEmpty then
                        Some(FunctionType([], [ { Input = never; Needs = noNeed; Output = never; Parameters = [] } ]))
                    else expected i
                let typed () =
                    visit i hint
                    flow i hint
                if hint.IsNone then
                    try faults.Tentatively typed
                    with
                    | CompileError("4.9", _, _) ->
                        blame ()
                        typed ()
                    | CompileError _ when faults.Collects -> typed ()
                elif not (hint |> Option.exists hasFlexible) then typed ()
                else
                    try faults.Tentatively typed
                    with
                    | CompileError("4.9", _, _) -> late.Add i
                    // Again, to report every error in the argument.
                    | CompileError _ when faults.Collects -> typed ()
        if late.Count > 0 then                                                       // [4.11]
            // What another item could have determined, and did not, has no values, such as the failures of a function
            // that never fails.
            for i in 0 .. items.Length - 1 do
                if not (isSpread i || late.Contains i) then expected i |> Option.iter bounds.Settle
            if late |> Seq.exists (fun i -> (expected i).IsNone) then blame ()
            let same (a: Argument) (b: Argument) =
                match a, b with
                | TypeArgument p, TypeArgument q -> p = q || algebra.Same(p, q)
                | NeedArgument p, NeedArgument q -> p = q || (algebra.NeedFits(p, q) && algebra.NeedFits(q, p))
                | _ -> false
            // Types the arguments again and again until the type parameters no longer change, and then once more.
            let infer () =
                let keep = final
                final <- false
                try
                    let mutable stable = false
                    let mutable round = 0
                    while not stable do
                        if round = 2 * (bounds.Count + 2) then
                            fail "4.11" pos "Inference does not converge. Write the types explicitly."
                        // Literal types can grow by one value in each round, so give them up.
                        if round = bounds.Count + 2 then bounds.WidenAll()
                        round <- round + 1
                        let before = bounds.Known()
                        for i in late do
                            let h = expected i
                            visit i (h |> Option.map (algebra.Subst (bounds.Known())))
                            flow i h
                        let after = bounds.Known()
                        stable <-
                            before.Count = after.Count
                            && after |> Map.forall (fun k v -> match before.TryFind k with Some u -> same u v | None -> false)
                finally
                    final <- keep
                for i in late do
                    visit i (expected i |> Option.map (algebra.Subst (bounds.Known())))
            if not bounds.HasStates then infer ()
            else
                try faults.Tentatively infer
                with CompileError _ as first ->
                    // The literal types of states may be too narrow, as for a counter that starts at 0.
                    bounds.WidenStates()
                    try faults.Tentatively infer
                    with CompileError _ -> raise first
        let need = needs |> Array.fold (fun acc n -> merge acc n pos) noNeed
        x.Build(List.ofArray items, [ for t in types -> t.Value ]), need

    // ---- .NET ----

    /// The type of i that a .NET type of a region stands for [6.2] [6.4]. 'parameters' are those of a generic method.
    member private x.TypeOf
        (clr: Type, constructors: Map<string, string>, env: Env, parameters: Map<string, Var>, pos: Pos)
        : Ty =
        /// 'inside' are the unions around a type.
        let rec typeOf (inside: Type list) (clr: Type) : Ty =
            let inner = typeOf inside
            match Interop.awaited clr with
            // i waits for the result of a task.
            | Some result -> inner result
            | None ->
                if clr = typeof<int64> then tInt
                elif clr = typeof<double> then tFloat
                elif clr = typeof<string> then tString
                elif clr = typeof<obj> then Top
                elif clr = typeof<Void> then unitType
                elif clr = typeof<byte[]> then Foreign bytesName
                elif clr.IsGenericParameter then TVar parameters[clr.Name]
                elif clr = typeof<bool> then
                    match env.TryType "%Bool" with
                    | Some(Builtin t) -> t
                    | _ -> failwith "The prelude does not define Bool."
                elif (Interop.itemOf clr).IsSome then ArrayOf(inner (fst (Interop.itemOf clr).Value))
                elif clr.IsSubclassOf typeof<Delegate> then
                    let invoke = nonNull (clr.GetMethod "Invoke")
                    let parts = [ for p in invoke.GetParameters() -> inner p.ParameterType ]
                    let input = plainSet [ for i in 0 .. parts.Length - 1 -> KPos i ] parts
                    FunctionType([], [ { Input = input; Needs = noNeed; Output = inner invoke.ReturnType; Parameters = [] } ])
                else
                    match Structs.tryFind clr, Interop.elementsOf clr with
                    | Some s, _ -> App(x.DefinitionOf(s.Name, env, pos), [ for a in clr.GetGenericArguments() -> inner a ])
                    | None, Some elements -> plainSet [ for i in 0 .. elements.Length - 1 -> KPos i ] (List.map inner elements)
                    | None, None ->
                        let inner (t: Type) =
                            if List.contains clr inside then
                                fail "6.4" pos $"The union '{clr.Name}' contains itself, so it needs a name in i. Define it there."
                            typeOf (clr :: inside) t
                        match Interop.casesOf clr, Interop.namedCases clr with
                        | [], [] -> Foreign(nonNull clr.FullName)
                        | [], cases ->
                            algebra.UnionOf
                                [ for case in cases do
                                      let d, fields = x.CaseOf(case, constructors, env, pos)
                                      let types = Map [ for key, field in fields -> key, inner field.PropertyType ]
                                      let keys = [ for key in types.Keys -> key ]
                                      match algebra.Named(d, Con(Some d, keys, [ for key in keys -> types[key] ])) with
                                      | Some named -> yield named
                                      | None ->
                                          fail "6.4" pos
                                              $"The case '{case.Name}' of '{clr.Name}' has fields of other types than '{Modules.display d.Name}'." ]
                        | cases, _ -> algebra.UnionOf [ for c in cases -> inner (c.GetParameters()[0]).ParameterType ]
        typeOf [] clr

    member private _.DefinitionOf(name: string, env: Env, pos: Pos) : Def =
        match env.TryType name with
        | Some(Named d) -> d
        | _ -> fail "6.4" pos $"The type '{Modules.display name}' is not in scope."

    /// The nominal type that a case of an F# union stands for, and its fields with the keys that they have there.
    member private x.CaseOf(case: UnionCaseInfo, constructors: Map<string, string>, env: Env, pos: Pos) : Def * (Key * PropertyInfo) list =
        let union = case.DeclaringType.Name
        match constructors.TryFind("#" + case.Name) with
        | None ->
            fail "6.4" pos $"The case '{case.Name}' of the F# union '{union}' stands for the nominal type '#{case.Name}', which is not in scope."
        | Some name ->
            let d = x.DefinitionOf(name, env, pos)
            let fields = case.GetFields()
            let fits (key: Key, field: PropertyInfo) =
                match key with
                | KPos _ -> true
                | KLab label -> Names.fromDotNet field.Name = label
            if d.Written.Length <> fields.Length || not (Seq.forall fits (Seq.zip d.Written fields)) then
                fail "6.4" pos $"The case '{case.Name}' of the F# union '{union}' does not have the fields of '#{case.Name}'."
            d, List.zip d.Written (List.ofArray fields)

    /// Records how to convert each struct and union in a .NET type.
    member private x.UseStructs(clr: Type, constructors: Map<string, string>, env: Env, pos: Pos) : unit =
        let use' (t: Type) = x.UseStructs(t, constructors, env, pos)
        let cross (inner: Type) =
            use' inner
            match Interop.toClr inner, Interop.fromClr inner with
            | Some toClr, Some fromClr -> toClr, fromClr
            | _ -> fail "6.4" pos $"'{clr.Name}' contains the .NET type '{inner.Name}', which has no i equivalent."
        let declared, elements = Structs.tryFind clr, Interop.elementsOf clr
        let cases, named = Interop.casesOf clr, Interop.namedCases clr
        if clr.IsArray then use' (nonNull (clr.GetElementType()))
        elif clr.IsSubclassOf typeof<Delegate> then
            let invoke = nonNull (clr.GetMethod "Invoke")
            for t in invoke.ReturnType :: [ for p in invoke.GetParameters() -> p.ParameterType ] do use' t
        elif declared.IsNone && elements.IsNone && cases.IsEmpty && named.IsEmpty then
            if clr.IsGenericType then
                for argument in clr.GetGenericArguments() do use' argument
        elif not (facts.Structs.ContainsKey clr) then
            // The members of the type that crosses, where an 'Object' is in the place of each type parameter.
            let erased = Interop.erased clr
            // A struct can contain itself, so record it before what it contains.
            facts.Structs[clr] <- ByCases []
            let read (d: Def) =
                match d.Body with
                | Some(Con(_, keys, _) as body) when not keys.IsEmpty -> x.Reads(body, pos)
                | _ -> ()
            facts.Structs[clr] <-
                if cases.IsEmpty && named.IsEmpty then
                    let d = declared |> Option.map (fun s -> x.DefinitionOf(s.Name, env, pos))
                    Option.iter read d
                    let keys =
                        match d, elements with
                        | Some d, _ -> d.Written
                        | _, elements -> [ for i in 0 .. elements.Value.Length - 1 -> KPos i ]
                    /// A struct has fields, and a tuple that is a class has properties.
                    let member' (t: Type) name : Reflection.MemberInfo * Type =
                        match t.GetField name with
                        | null ->
                            let property = nonNull (t.GetProperty name)
                            property, property.PropertyType
                        | field -> field, field.FieldType
                    ByFields(
                        d,
                        [ for key in keys do
                              let spelled =
                                  match key with
                                  | KLab l -> Names.pascal l
                                  | KPos n -> $"Item{n + 1}"
                              let toClr, fromClr = cross (snd (member' clr spelled))
                              yield key, fst (member' erased spelled), toClr, fromClr ])
                elif cases.IsEmpty then
                    ByNames(
                        FSharpValue.PreComputeUnionTagMemberInfo erased,
                        [ for case, erased in List.zip named (Interop.namedCases erased) do
                              let d, fields = x.CaseOf(case, constructors, env, pos)
                              read d
                              yield
                                  d,
                                  FSharpValue.PreComputeUnionConstructorInfo erased,
                                  [ for (key, field), member' in Seq.zip fields (erased.GetFields()) do
                                        let toClr, fromClr = cross field.PropertyType
                                        yield key, member', toClr, fromClr ] ])
                else
                    let converted =
                        [ for case, constructor in List.zip cases (Interop.casesOf erased) do
                              let toClr, fromClr = cross (case.GetParameters()[0]).ParameterType
                              yield constructor, toClr, fromClr ]
                    // i sees of an array and of a function only that it is one, and which constructor made a set.
                    let rec kinds (m: Interop.Marshal) : string list =
                        match m with
                        | Interop.MArray _ -> [ "Array" ]
                        | Interop.MFunction _ -> [ "Function" ]
                        | Interop.MBytes -> [ bytesName ]
                        | Interop.MObject t -> [ string t.FullName ]
                        | Interop.MOpaque -> []
                        | Interop.MStruct inner ->
                            match facts.Structs[inner] with
                            | ByFields(Some d, _) -> [ d.Name ]
                            | ByFields(None, parts) -> [ $"{parts.Length} elements" ]
                            | ByCases cases -> [ for _, toClr, _ in cases do yield! kinds toClr ]
                            | ByNames(_, cases) -> [ for d, _, _ in cases -> d.Name ]
                        | _ -> [ string m ]
                    let all = [ for _, toClr, _ in converted do yield! kinds toClr ]
                    if (List.distinct all).Length < all.Length then
                        fail "6.4" pos $"i cannot tell the cases of the union '{clr.Name}' apart."
                    ByCases converted

    /// The type of a method of a foreign region follows from its signature [6.4].
    member private x.ForeignMethod
        (e: Expr, method': Reflection.MethodInfo, isPure: bool, constructors: Map<string, string>, env: Env, pos: Pos)
        : Ty =
        let generics =
            if method'.IsGenericMethodDefinition then List.ofArray (method'.GetGenericArguments()) else []
        for t in generics do
            let special =
                t.GenericParameterAttributes &&& Reflection.GenericParameterAttributes.SpecialConstraintMask
            if t.GetGenericParameterConstraints().Length > 0 || special <> Reflection.GenericParameterAttributes.None then
                fail "6.4" pos $"'{method'.Name}' constrains its type parameter '{t.Name}', which i cannot satisfy."
        // Every i value is an 'Object', so one instance of a generic method serves every type.
        let called =
            if generics.IsEmpty then method'
            else method'.MakeGenericMethod(Array.create generics.Length typeof<obj>)
        let cross (convert: Type -> Interop.Marshal option) (t: Type) =
            match convert t with
            | Some m ->
                x.UseStructs(t, constructors, env, pos)
                m
            | None when (Interop.awaited t).IsSome ->
                fail "6.4" pos $"'{method'.Name}' receives a task, which has no i equivalent. Only a result can be one."
            | None -> fail "6.2" pos $"'{method'.Name}' uses the .NET type '{t.Name}', which has no i equivalent."
        let parameters = List.ofArray (method'.GetParameters())
        let isParams (p: Reflection.ParameterInfo) =
            p.IsDefined(typeof<ParamArrayAttribute>, false)
            || p.IsDefined(typeof<Runtime.CompilerServices.ParamCollectionAttribute>, false)
        let isNeed (p: Reflection.ParameterInfo) = p.IsDefined(typeof<I.Runtime.NeedAttribute>, false)
        let needs, arguments = parameters |> List.partition isNeed
        if parameters <> arguments @ needs then fail "6.4" pos $"The needs of '{method'.Name}' must be its last parameters."
        let variadic =
            match List.tryLast arguments with
            | Some last -> needs.IsEmpty && isParams last
            | None -> false
        let services =
            [ for p in needs do
                  cross Interop.toClr p.ParameterType |> ignore
                  match facts.Structs.TryGetValue p.ParameterType with
                  | true, ByFields(Some d, _) -> yield d, p.ParameterType
                  | _ -> fail "6.4" pos $"The need '{p.Name}' of '{method'.Name}' must be a nominal type." ]
        if (List.distinctBy fst services).Length < services.Length then fail "4.6" pos "A service is listed twice."
        facts.Externs[e] <-
            { Method = called
              Parameters = [ for p in arguments -> cross Interop.toClr p.ParameterType ]
              Result = cross Interop.resultFrom method'.ReturnType
              Services = List.map snd services
              Variadic = variadic }
        let typeParameters =
            Map [ for t in generics -> t.Name, { Var.Create(Names.pascal t.Name) with Kind = Some TypeKind } ]
        // A function that the region receives keeps its services, and the region calls it with those of the call.
        let types = [ for p in arguments -> x.TypeOf(p.ParameterType, constructors, env, typeParameters, pos) ]
        let isFunction (t: Ty) = match t with FunctionType _ -> true | _ -> false
        let passed =
            if not (List.exists isFunction types) then None
            else Some { Var.Create "N" with Added = true; Kind = Some NeedKind }
        let variables = match passed with Some v -> Set.singleton v | None -> Set.empty
        let types =
            [ for t in types ->
                  match t with
                  | FunctionType(bound, [ signature ]) -> FunctionType(bound, [ { signature with Needs = needOf [] variables } ])
                  | t -> t ]
        // A region's function is called by name like any other, by the names that its signature gives [6.4].
        let names =
            let spelled =
                [ for p in List.truncate (arguments.Length - (if variadic then 1 else 0)) parameters ->
                      Names.fromDotNet (nonNull p.Name) ]
            [ for i, name in List.indexed spelled do
                  if (spelled |> List.filter ((=) name)).Length = 1 then
                      yield { Key = KPos i; Name = Some name; Optional = false } ]
        let input =
            let keys count = [ for i in 0 .. count - 1 -> KPos i ]
            match List.rev types with
            | ArrayOf element :: before when variadic ->
                algebra.OpenOf(keys before.Length, List.rev before, element, never, [])
            | _ -> plainSet (keys types.Length) types
        // Nobody has promised that the type says what the function does.
        let unknown =
            match env.TryType "%Foreign" with
            | Some(Named d) when not isPure -> [ d ]
            | _ -> []
        let need = needOf [ for d in List.distinct (List.map fst services @ unknown) -> d, App(d, []) ] variables
        let bound = [ for t in generics -> typeParameters[t.Name] ] @ Option.toList passed
        let output = x.TypeOf(method'.ReturnType, constructors, env, typeParameters, pos)
        FunctionType(bound, [ { Input = input; Needs = need; Output = output; Parameters = names } ])

    /// Converts each i function to the delegate that the region expects. The compiler chose the delegate types from
    /// the types of the functions, so they are not checked again.
    member private x.BindFunctions
        (e: Expr, method': Reflection.MethodInfo, functions: Expr list, constructors: Map<string, string>, env: Env, pos: Pos)
        : Ty =
        facts.Binds[e] <-
            [ for function', parameter in List.zip functions (List.ofArray (method'.GetParameters())) do
                  let t, _ = x.Expr(function', env, None)
                  let delegate' = parameter.ParameterType
                  let invoke = nonNull (delegate'.GetMethod "Invoke")
                  let types = [ for p in invoke.GetParameters() -> p.ParameterType ]
                  let needs =
                      match algebra.Members t with
                      | [ FunctionType(_, [ a ]) ] -> a.Needs.Services.Length
                      | _ -> 0
                  for clr in invoke.ReturnType :: types do x.UseStructs(clr, constructors, env, pos)
                  let convert (find: Type -> Interop.Marshal option) (clr: Type) =
                      match find clr with
                      | Some m -> m
                      | None -> fail "6.4" pos $"A region cannot receive the .NET type '{clr.Name}'."
                  yield
                      Interop.MFunction(
                          delegate',
                          List.map (convert Interop.fromClr) types,
                          convert Interop.toClr invoke.ReturnType,
                          needs
                      ) ]
        unitType

    // ---- blocks [3.10] [3.11] [4.11] [4.12] ----

    /// Checks the statements of a block. Returns the scope, the type of the last expression, and the requirements.
    member x.Block(statements: Stmt list, last: Expr option, up: Env, hint: Ty option) : Env * Ty option * Need =
        let env = Env up
        let need = ref noNeed
        x.Statements(statements, env, (fun added place -> need.Value <- merge need.Value added place))
        match last with
        | None -> env, None, need.Value
        | Some e ->
            let t, m = x.Expr(e, env, hint)
            env, Some t, merge need.Value m (Ast.exprPos e)

    /// Checks the statements of a module, and adds what they define to a scope. 'require' takes what each of them needs.
    member x.Define(statements: Stmt list, env: Env, require: Need -> Pos -> unit) : unit =
        x.Statements(statements, env, require)
        for statement in statements do
            match statement with
            | Let(p, pattern, _) ->
                for name in Ast.patNames pattern do
                    if Modules.display name = Modules.sourceFunction then x.Source(statement, name, p, env)
            | _ -> ()

    /// Notes the nominal types whose source a function says [5.8].
    member private x.Source(statement: Stmt, name: string, pos: Pos, env: Env) : unit =
        /// The types of the module. Those that a function defines have no name here.
        let own = HashSet<Def>(seq { for pair in facts.TypeDefs do if (Ast.stmtPos pair.Key).File = pos.File then yield pair.Value })
        let refuse () =
            faults.Report(
                "5.8", pos,
                "'to_source' must be a function that takes any value of a nominal type of this module and returns its source as a String, "
                + "without a service, as in 'to_source = (point : #Point) -> String { ... }'.")
        /// The type of the result for any value of a type, if the function takes them all without a service.
        let result (d: Def) =
            let value = App(d, [ for v in d.Params -> TVar { Var.Create v.Name with Kind = v.Kind } ])
            let scope = Env env
            scope.Names["%value"] <- value
            let at (node: Node) = Expr({ File = -1; Line = 1; Column = 1 }, node)
            try
                let t, need = faults.Tentatively(fun () -> x.Expr(at (Call(at (Var name), at (Set [ Elem(at (Var "%value")) ]))), scope, None))
                if need = noNeed then Some t else None
            with CompileError _ -> None
        let taken =
            [ for t in algebra.Kinds env.Names[name] do
                  match t, statement with
                  | FunctionType(_, arrows), Let(_, _, Expr(_, Fn _)) ->
                      for arrow in arrows do
                          match arrow.Input with
                          | Con(None, [ KPos 0 ], [ part ]) ->
                              for kind in algebra.Kinds part do
                                  match kind with
                                  | Con(Some d, _, _) when own.Contains d -> yield Some d
                                  | _ -> yield None
                          | _ -> yield None
                  | _ -> yield None ]
        // A definition with an error has no type, and the error is reported.
        if env.Names[name] <> never then
            if taken.IsEmpty || List.contains None taken then refuse ()
            else
                let definitions = taken |> List.choose id |> List.distinct
                if definitions |> List.forall (fun d -> match result d with Some t -> algebra.Fits(t, tString) | None -> false) then
                    facts.Sources[statement] <- definitions
                else refuse ()

    /// Checks statements, and adds what they define to a scope. 'require' takes what each of them needs.
    member private x.Statements(statements: Stmt list, env: Env, require: Need -> Pos -> unit) : unit =
        x.TypeDefinitions(statements |> List.filter (function TypeDef _ -> true | _ -> false), env)
        let lets = statements |> List.filter (function TypeDef _ -> false | _ -> true) |> Array.ofList
        let owner = Dictionary<string, int>()
        for i, s in Array.indexed lets do
            match s with
            | Let(p, pattern, _) ->
                for v in Ast.patNames pattern do
                    if owner.ContainsKey v then
                        faults.Report("3.10", p, $"'{v}' is defined more than once in the same block.")
                    owner[v] <- i
            | _ -> ()
        let right s =
            match s with
            | Let(_, _, e)
            | Do(_, e) -> e
            | TypeDef _ -> failwith "A type definition has no expression."
        let uses =
            [| for s in lets ->
                // A default can use the names that its own pattern binds before it.
                let defaulted =
                    match s with
                    | Let(_, pattern, _) ->
                        Set.difference (Set.unionMany (List.map Ast.free (Ast.patDefaults pattern))) (set (Ast.patNames pattern))
                    | _ -> Set.empty
                Set.union (Ast.free (right s)) defaulted
                |> Seq.choose (fun v -> match owner.TryGetValue v with | true, i -> Some i | _ -> None)
                |> Set.ofSeq |]
        // A definition whose right side is written as a function [3.11].
        let isFunction =
            [| for s in lets ->
                match s with
                | Let(_, Pattern(_, (PName _ | PAnn(Some _, _))), Expr(_, Fn _)) -> true
                | _ -> false |]
        let early (used: Set<int>) (i: int) (p: Pos) =
            let todo = Stack<int>(used)
            let seen = HashSet<int>()
            while todo.Count > 0 do
                let j = todo.Pop()
                if seen.Add j then
                    if isFunction[j] then
                        for k in uses[j] do todo.Push k
                    elif j >= i then
                        let name = match lets[j] with Let(_, q, _) -> List.head (Ast.patNames q) | _ -> ""
                        faults.Report("3.11", p, $"'{name}' is used before it has a value.")
        for i, s in Array.indexed lets do
            if not isFunction[i] then early uses[i] i (Ast.stmtPos s)
        // The names of a definition that has an error, except those with a written type.
        let forget (i: int) =
            match lets[i] with
            | Let(_, Pattern(_, PAnn(Some name, _)), _) when env.Names.ContainsKey name -> ()
            | Let(_, pattern, _) -> for name in Ast.patNames pattern do env.Names[name] <- never
            | _ -> ()
        let patterns =
            [| for i, s in Array.indexed lets ->
                match s with
                | Let(_, pattern, _) ->
                    let otherwise () =
                        forget i
                        None
                    faults.Attempt(otherwise, fun () -> Some(x.Resolve(pattern, env)))
                | _ -> None |]
        // The definitions whose names have types before their values are checked.
        let annotated =
            patterns
            |> Array.indexed
            |> Array.choose (fun (i, p) ->
                match p with
                | Some { Shape = Annotated(name, t) } ->
                    name |> Option.iter (fun n ->
                        env.Names[n] <- t
                        facts.Note(patterns[i].Value.Pos, t))
                    Some i
                | None when lets[i].IsLet -> Some i
                | _ -> None)
            |> Set.ofArray
        let define (group: int list) : Need =
            let first = group.Head
            if group.Length > 1 || (Set.difference uses[first] annotated).Contains first then
                // A recursive group without written types [4.11].
                let name i =
                    match patterns[i] with
                    | Some { Shape = Name n } -> n
                    | _ -> failwith "A recursive definition has no name."
                for i in group do
                    if not isFunction[i] then fail "3.11" (Ast.stmtPos lets[i]) "Only a function can refer to itself."
                    env.Names[name i] <- x.Function(right lets[i], env, None, true)
                let before = faults.Count
                let keep = final
                final <- false
                try
                    let mutable stable = false
                    let mutable round = 0
                    while not stable do
                        if round = 2 * (group.Length + 2) then
                            let at = Ast.stmtPos lets[first]
                            if faults.Count > before then giveUp at
                            fail "4.11" at $"The type of '{name first}' does not converge. Write its result type with '->'."
                        round <- round + 1
                        let next =
                            [ for i in group ->
                                  let t = x.Function(right lets[i], env, None, false)
                                  // Literal types can grow by one value in each round, so give them up.
                                  i, (if round > group.Length + 2 then x.WidenOutputs t else t) ]
                        stable <- next |> List.forall (fun (i, t) -> algebra.Fits(t, env.Names[name i]))
                        for i, t in next do env.Names[name i] <- t
                finally
                    final <- keep
                for i in group do
                    x.Function(right lets[i], env, None, false) |> ignore
                    facts.Note(patterns[i].Value.Pos, env.Names[name i])
                noNeed
            else
                let i = first
                let statement = lets[i]
                let pos = Ast.stmtPos statement
                let expected =
                    match patterns[i] with
                    | Some { Shape = Annotated(_, t) } -> Some t
                    | _ -> None
                let t, need = x.Expr(right statement, env, expected)
                match patterns[i] with
                | None ->
                    if statement.IsDo && not (algebra.Fits(t, unitType)) then
                        fail "4.12" pos $"The value of type {show t} is discarded."
                    need
                | Some({ Shape = Annotated(_, u) } as p) ->
                    if not (algebra.Fits(t, u)) then fail "4.12" pos $"The value is {show t}, which does not fit {show u}.{x.Grouping t}"
                    x.Reaches(p, u)
                    need
                | Some p ->
                    if not (algebra.IsEmpty t) && not (x.CanMatch(p, t)) then
                        fail "4.7" p.Pos $"{show t} cannot match this pattern."
                    x.Distinguish(p, t)
                    let rest = algebra.Without(t, x.Matched(p, t))
                    if not (algebra.IsEmpty rest) then
                        faults.Report("4.7", p.Pos, $"The patterns are not exhaustive. Missing: {x.ShowMissing(rest, 3)}.")
                    x.Reaches(p, t)
                    let bound = Dictionary<string, Ty>()
                    x.Bind(p, t, bound)
                    for pair in bound do env.Names[pair.Key] <- pair.Value
                    merge need (x.Defaults(p, bound, env)) pos
        for group in Graphs.groups [ 0 .. lets.Length - 1 ] (fun i -> Set.difference uses[i] annotated) do
            let otherwise () =
                List.iter forget group
                noNeed
            require (faults.Attempt(otherwise, fun () -> define group)) (Ast.stmtPos lets[group.Head])

    member private x.TypeDefinitions(definitions: Stmt list, env: Env) =              // [4.2]
        let own = Dictionary<string, Def>()
        let parts =
            definitions |> List.map (fun s ->
                match s with
                | TypeDef(p, name, parameters, body) -> s, p, name, parameters, body
                | _ -> failwith "Expected a type definition.")
        // A name whose definition has an error stands for no type, and using it causes no other error.
        let forget (name: string) =
            env.Types[name] <- Unknown
            if Ast.isNominal name then env.Names[name] <- never
        for statement, p, name, parameters, (TypeX(_, node)) in parts do
            if own.ContainsKey name then faults.Report("3.10", p, $"'{name}' is defined more than once in the same block.")
            let definition =
                cached definitionCache statement (fun () -> Def.Create(name, List.map Var.Create parameters))
            definition.IsNominal <- Ast.isNominal name
            own[name] <- definition
            env.Types[name] <- Named definition
            facts.TypeDefs[statement] <- definition
            match node with
            | TSet(_, others) when definition.IsNominal && not (Others.isNone others) ->
                faults.Report("4.2", p, $"'{name}' is a nominal type, so its keys are fixed.")
                forget name
            | TSet _ -> ()
            | _ when definition.IsNominal ->
                faults.Report("4.2", p, $"'{name}' is a nominal type, so it must be defined as a set type.")
                forget name
            | _ -> ()
        // Find the references within this group of definitions, and the type parameters of enclosing functions.
        let references = Dictionary<string, List<string * TypeX list * Pos>>()
        let outer = Dictionary<string, HashSet<Var>>()
        // The arguments that each definition passes to a named type of this group or of another.
        let passed = Dictionary<string, List<Def * TypeX list>>()
        for _, _, name, parameters, body in parts do
            references[name] <- List()
            outer[name] <- HashSet()
            passed[name] <- List()
            let parameter (bound: string list) (n: string) =
                if not (List.contains n bound) then
                    match env.TryType n with
                    | Some(Parameter v) -> outer[name].Add v |> ignore
                    | Some(Named d) -> outer[name].UnionWith(List.truncate d.Captured d.Params)
                    | _ -> ()
            let rec scan (bound: string list) (TypeX(p, node) as t) =
                List.iter (parameter bound) (Ast.needVariables t)
                match node with
                | TName(n, arguments) ->
                    if not (List.contains n bound) then
                        match env.TryType n with
                        | Some(Named d) when not arguments.IsEmpty -> passed[name].Add((d, arguments))
                        | _ -> ()
                        if own.ContainsKey n then references[name].Add((n, arguments, p)) else parameter bound n
                    List.iter (scan bound) arguments
                | TGeneric(names, t) -> scan (names @ bound) t
                | _ -> List.iter (scan bound) (Ast.typeParts t)
            scan parameters body
        let order = Graphs.groups [ for _, _, name, _, _ in parts -> name ] (fun n -> [ for target, _, _ in references[n] -> target ])
        for group in order do
            for name in group do
                let parameters = [ for v in own[name].Params -> v.Name ]
                for target, arguments, p in references[name] do
                    let changes (i: int, a) =
                        mentions parameters a
                        && match a with
                           | TypeX(_, TName(n, [])) -> not (List.contains n parameters)
                           // Needs are passed on as they are, in their place.
                           | TypeX(_, TSet([], { Any = false; Positions = Some(TypeX(_, TName(n, []))); Labels = None })) ->
                               List.tryFindIndex ((=) n) parameters <> Some i
                           | _ -> true
                    if List.contains target group && arguments |> List.indexed |> List.exists changes then
                        let message = $"In a recursive reference from '{name}', '{target}' can only take the original type parameters."
                        faults.Report("4.2", p, message)
                        forget name
        // A name stands for what is written, also when that uses a type parameter of an enclosing function. The
        // parameter then becomes one of the definition, which each use supplies.
        for group in order do
            let captured =
                [ for name in group do
                      yield! outer[name]
                      for target, _, _ in references[name] do
                          if not (List.contains target group) then
                              yield! List.truncate own[target].Captured own[target].Params ]
                |> List.distinct
                |> List.sort
            for name in group do
                let d = own[name]
                d.Params <- captured @ List.skip d.Captured d.Params
                d.Captured <- captured.Length
        let written = dict [ for _, p, name, parameters, body in parts -> name, (p, parameters, body) ]
        // That a parameter stands for needs must be known before a definition that passes it on is read, which in a
        // recursive group can be before the definition that uses it.
        let needs = dict [ for _, _, name, _, body in parts -> name, needNames body ]
        let stands (name: string) (parameter: string) =
            needs[name].Contains parameter
            || passed[name]
               |> Seq.exists (fun (target, arguments) ->
                   let parameters = List.skip target.Captured target.Params
                   parameters.Length = arguments.Length
                   && List.zip parameters arguments
                      |> List.exists (fun (v, argument) ->
                          v.Kind = Some NeedKind
                          && match argument with
                             | TypeX(_, TSet(_, { Positions = Some(TypeX(_, TName(n, []))) })) -> n = parameter
                             | TypeX(_, TNeeds(_, names)) -> List.contains parameter names
                             | _ -> false))
        let mutable settled = false
        while not settled do
            settled <- true
            for _, _, name, parameters, _ in parts do
                let definition = own[name]
                for n, v in List.zip parameters (List.skip definition.Captured definition.Params) do
                    if v.Kind.IsNone && stands name n then
                        v.Kind <- Some NeedKind
                        settled <- false
        // Definitions that others use come first, so that a generic function type can be named before its definition.
        let define (name: string) =
            let _, parameters, body = written[name]
            let inner = Env env
            let definition = own[name]
            List.iter2 (fun n v -> inner.Types[n] <- Parameter v) parameters (List.skip definition.Captured definition.Params)
            let t = x.Type(body, inner)
            match body with
            | TypeX(_, TSet(items, _)) -> definition.Written <- [ for key, _ in items -> key ]
            | _ -> ()
            definition.Body <-
                Some(
                    match t with
                    | Con(_, keys, elements) when definition.IsNominal -> Con(Some definition, keys, elements)
                    | _ -> t)
        let known (name: string) = not env.Types[name].IsUnknown
        isDefining <- true
        try
            for name in List.concat order do
                let otherwise () =
                    forget name
                    own[name].Body <- Some never
                if known name then faults.Attempt(otherwise, fun () -> define name) else otherwise ()
        finally
            isDefining <- false
        for _, p, name, _, _ in parts do
            // Follows the members of a union that no set, array, or function guards. An alias can pass an argument
            // through to such a place, so its parameters stand for their arguments.
            let rec dive (t: Ty) (path: Set<Def * Ty list>) (arguments: Map<Var, Ty>) =
                match t with
                | Union xs -> for y in xs do dive y path arguments
                | Where(inside, outside) -> for y in inside @ outside do dive y path arguments
                | TVar v ->
                    match arguments.TryFind v with
                    | Some a -> dive a path Map.empty
                    | None -> ()
                | App(d, given) when not d.IsNominal ->
                    let given =
                        given |> List.map (fun a -> algebra.Subst (Map [ for pair in arguments -> pair.Key, TypeArgument pair.Value ]) a)
                    if path |> Set.exists (fun (e, earlier) -> e = d && (earlier = given || path.Count > 64)) then
                        fail "4.2" p $"'{name}' is defined as itself."
                    let bound = if given.Length = d.Params.Length then Map(List.zip d.Params given) else Map.empty
                    d.Body |> Option.iter (fun b -> dive b (path.Add((d, given))) bound)
                | _ -> ()
            let otherwise () =
                forget name
                own[name].Body <- Some never
            faults.Attempt(otherwise, fun () -> dive (applied own[name]) Set.empty Map.empty)
        let written = List.ofSeq combined
        combined.Clear()
        for syntax, t in written do faults.Attempt(ignore, fun () -> x.HasValues(syntax, t))
        for pair in own do
            let d = pair.Value
            if d.IsNominal && known pair.Key then
                match d.Body with
                | Some(Con(_, keys, elements)) ->
                    env.Names[pair.Key] <-
                        let input = Con(None, keys, elements)
                        // The parameters of enclosing functions are not the constructor's to determine.
                        FunctionType(
                            List.skip d.Captured d.Params,
                            [ { Input = input; Needs = noNeed; Output = applied d; Parameters = [] } ]
                        )
                | _ -> failwith "A constructed type has no set."

// ---- the predefined names [4.15] ----

let preludeSource =
    """#True = ()
#False = ()
Bool = #True | #False
#Fail = [E](raise = (E) -> Never)
#Syntax = (String, String, Array[#Syntax])
#Foreign = ()
#Compiler = (
	parse = (text : String, line : Int, column : Int) -> #Syntax,
	at = (syntax : #Syntax, line : Int, column : Int) -> #Syntax,
	compile = (language : String, options : String, text : String) -> #Syntax,
)"""

let private numeric = "(Int, Int) -> Int & (Float, Float) -> Float"
let private comparison = "(Int, Int) -> Bool & (Float, Float) -> Bool"

let private operators =
    [ for o in [ "+"; "-"; "*"; "/"; "%" ] do yield o, numeric
      for o in [ "<"; "<="; ">"; ">=" ] do yield o, comparison
      for o in [ "=="; "!=" ] do yield o, "(Data, Any) -> Bool & (Any, Data) -> Bool"
      yield "<>", "(String, String) -> String"
      yield "%neg", "(Int) -> Int & (Float) -> Float"
      yield "panic", "(String) -> Never"
      // Templates build the arrays of their syntax with it [7.2].
      yield "%array", "[A](..A) -> Array[A]" ]

/// Checks the prelude and returns the outermost scope.
let prelude (checker: Checker) (statements: Stmt list) : Env =
    let root = Env null
    for name, t in [ "Int", tInt; "Float", tFloat; "String", tString; "Data", Data; "Any", Top; "Never", never ] do
        root.Types[name] <- Builtin t
    root.Types["Array"] <- ArrayName
    let env, _, _ = checker.Block(statements, None, root, None)
    let named n =
        match env.Types[n] with
        | Named d -> d
        | _ -> failwith $"'{n}' is not defined."
    env.Types["%Bool"] <- Builtin(App(named "Bool", []))
    env.Types[Broken] <- Unknown
    env.Names[Broken] <- never
    for n in [ "True"; "False"; "Foreign" ] do
        env.Types["%" + n] <- env.Types["#" + n]
        env.Names["%" + n] <- env.Names["#" + n]
    // Only the compiler makes one: for the host [5.1], and for the calls that it makes itself [7.1].
    for name in [ "#Foreign"; "#Compiler" ] do env.Names.Remove name |> ignore
    for name, t in operators do
        env.Names[name] <- checker.Type(Parser.parseType t, env)
    env
