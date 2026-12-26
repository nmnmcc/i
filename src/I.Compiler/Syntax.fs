// SPDX-License-Identifier: GPL-3.0-or-later

/// The syntax tree and diagnostics. Macros observe these unions (see the encoding in Macro.fs),
/// so the case names are part of the language.
namespace I.Compiler

type Pos = { File: int; Line: int; Column: int }

/// A violation of a rule in SPEC.md. The rule number determines the diagnostic ID.
type Fault =
    { Rule: string
      Message: string
      Pos: Pos option }

/// Ends the analysis of a part of a program that violates a rule.
exception CompileError of rule: string * message: string * pos: Pos option

/// All that is wrong with a program, in the order of its text.
exception CompileErrors of Fault list

[<AutoOpen>]
module Errors =
    let fail rule pos message : 'a = raise (CompileError(rule, message, Some pos))
    /// Reports an error whose position the caller supplies later.
    let failHere rule message : 'a = raise (CompileError(rule, message, None))

    /// The name that stands for one whose definition has an error. No source can write it.
    [<Literal>]
    let Broken = "%error"

    /// Gives up on a part of a program because of an error that is reported elsewhere.
    let giveUp pos : 'a = raise (CompileError("", "", Some pos))

/// Collects what is wrong with a program, so that one error does not hide the others. What has an error gets the type
/// 'Never', whose values fit everywhere, so that it causes no further errors.
type Faults() =
    let found = System.Collections.Generic.List<Fault>()
    let explanations = System.Collections.Generic.Dictionary<struct (string * Pos), string>()
    let mutable attempts = 0

    /// Whether an error is collected here. Otherwise the caller tries something else.
    member _.Collects = attempts = 0

    member _.Count = found.Count

    member _.Add(rule: string, message: string, pos: Pos option) =
        if message <> "" then
            let explanation =
                match pos with
                | Some pos ->
                    match explanations.TryGetValue(struct (rule, pos)) with
                    | true, explanation -> " " + explanation
                    | _ -> ""
                | None -> ""
            found.Add { Rule = rule; Message = message + explanation; Pos = pos }

    /// Says what the error of a rule at a place means, if there is one. A step before the one that finds it knows.
    member _.Explain(rule: string, pos: Pos, explanation: string) = explanations[struct (rule, pos)] <- explanation

    /// Reports an error that does not keep the analysis from going on.
    member x.Report(rule: string, pos: Pos, message: string) =
        if x.Collects then x.Add(rule, message, Some pos) else fail rule pos message

    /// Runs a step. If it violates a rule, the result is that of 'otherwise'.
    member x.Attempt(otherwise: unit -> 'a, step: unit -> 'a) : 'a =
        try step ()
        with CompileError(rule, message, pos) when x.Collects ->
            x.Add(rule, message, pos)
            otherwise ()

    /// Runs a step whose errors the caller handles.
    member _.Tentatively(step: unit -> 'a) : 'a =
        attempts <- attempts + 1
        try step ()
        finally attempts <- attempts - 1

    /// The errors in the order of the text. The checker can visit an expression again when it knows more, so the last
    /// error of a rule at a place counts.
    member _.All : Fault list =
        List.ofSeq found
        |> List.rev
        |> List.distinctBy (fun fault -> fault.Rule, fault.Pos)
        |> List.sortBy (fun fault -> fault.Pos)

/// The key of an element of a set: a position or a label [3.8]. Positions order before labels.
type Key =
    | KPos of int
    | KLab of string

type Lit =
    | LInt of int64
    | LFloat of float
    | LStr of string

// ---- expressions, patterns, and type syntax [3.5] ----
// Every node is a distinct object. The checker records information for the back end by object identity.

type Expr = Expr of Pos * Node

and Node =
    | Lit of Lit
    | Var of string
    | Set of Item list
    /// The second expression is always a Set node.
    | Call of Expr * Expr
    | Fn of string list * Branch list
    | Block of Stmt list * Expr
    | Get of Expr * Key
    | Give of Expr * Expr
    /// A generic function with type arguments, such as `map[Int, String]` [4.10].
    | Instantiate of Expr * TypeX list
    /// A .NET member or a runtime intrinsic [6.1].
    /// A public static method of a foreign region [6.4]. The linker creates it after macro expansion. 'constructors' has the
    /// internal names of the nominal types that the region can see, by those that they have there.
    | External of System.Reflection.MethodInfo * isPure: bool * constructors: Map<string, string>
    /// Gives a region the i functions that it calls [6.4]. The linker creates it.
    | Bind of System.Reflection.MethodInfo * Expr list * constructors: Map<string, string>
    /// A syntax template [7.2].
    | Quote of Expr
    /// An insertion into a template [7.2].
    | Unquote of Expr
    /// A call that the compiler makes [7.1], with type arguments. Its arguments are written as those of a call, but cannot
    /// be spread.
    | Macro of string * TypeX list * Item list

and Item =
    | Elem of Expr
    | Field of string * Expr
    | Spread of Expr

and Branch =
    { BPos: Pos
      Pat: Pattern
      Guard: Expr option
      Services: (string * TypeX) list
      Result: TypeX option
      Body: Expr }

/// What a set pattern or a set type says about the keys that its items leave [3.8].
and Others<'a> =
    { /// '..': there can be any others.
      Any: bool
      /// '..x': the further positions.
      Positions: 'a option
      /// '.. = x': the other labels.
      Labels: 'a option }

and Pattern = Pattern of Pos * PatNode

and PatNode =
    /// An insertion into a pattern of a template [7.2].
    | PInsert of Expr
    | PName of string
    | PWild
    | PAnn of string option * TypeX
    | PLit of Lit
    | PCon of string * Pattern
    /// The subpatterns, and what takes the other keys.
    | PSet of (Key * Pattern) list * Others<Pattern>
    /// A pattern with the value that it takes when its key is not there [4.16].
    | PDefault of Pattern * Expr

and TypeX = TypeX of Pos * TypeNode

and TypeNode =
    | TName of string * TypeX list
    /// The type of one value, written as that value [4.1].
    | TLiteral of Lit
    /// The elements, and the types of the other keys.
    | TSet of (Key * TypeX) list * Others<TypeX>
    /// A list of needs that is not a set type, such as '(..N, #Timer)': only an argument for a parameter for needs
    /// can be written this way [4.6].
    | TNeeds of services: TypeX list * variables: string list
    /// The input of a function type that names parameters or leaves them out [4.16]: the key, the name, whether the
    /// key can be left out, and the type of each parameter, and the types of the other keys.
    | TParameters of (Key * string option * bool * TypeX) list * Others<TypeX>
    | TOr of TypeX list
    /// `A & B` and `A - B`: the values of both types, and those of the first that are not in the second.
    | TBoth of TypeX * TypeX
    | TWithout of TypeX * TypeX
    | TFn of Arrow list
    /// A type with parameters, `[A, B] T`. A name can stand for it, as for any type [4.2].
    | TGeneric of string list * TypeX
    /// Type arguments for a type that is written in place, such as `{ [A] (A, A) }[Int]`. Arguments for a name are
    /// part of 'TName'.
    | TApply of TypeX * TypeX list
    | TGroup of TypeX
    /// A .NET type [6.3].
    | TForeign of string
    /// '_' among the type arguments of a function: the parameter is left to be determined [4.10].
    | THole
    /// An insertion into a type of a template [7.2].
    | TInsert of Expr

and Arrow =
    { Input: TypeX
      Needs: TypeX list
      NeedVars: string list
      Output: TypeX }

and Stmt =
    | TypeDef of Pos * string * string list * TypeX
    | Let of Pos * Pattern * Expr
    | Do of Pos * Expr

/// One item of the imports of a module [3.14].
type Import =
    { /// The place of the item, and of the path in it.
      Pos: Pos
      At: Pos
      Alias: string option
      /// Exported names that are also used without the module name.
      Names: (Pos * string) list
      Path: string }

/// One item of the exports of a module [3.14].
type Export =
    { Pos: Pos
      Name: string
      /// The name is followed by '(..)'.
      Constructor: bool }

type SourceFile =
    { Imports: Import list
      Exports: Export list
      Statements: Stmt list }

module Others =
    /// There are no other keys.
    let none<'a> : Others<'a> = { Any = false; Positions = None; Labels = None }

    let isNone (others: Others<'a>) = not others.Any && others.Positions.IsNone && others.Labels.IsNone

    let map (f: 'a -> 'b) (others: Others<'a>) : Others<'b> =
        { Any = others.Any
          Positions = Option.map f others.Positions
          Labels = Option.map f others.Labels }

    let toList (others: Others<'a>) : 'a list = Option.toList others.Positions @ Option.toList others.Labels

module Ast =
    /// A name that starts with '#' denotes a nominal type and its constructor [4.2].
    let isNominal (name: string) = name.StartsWith '#'

    let exprPos (Expr(p, _)) = p
    let patPos (Pattern(p, _)) = p

    /// The place of the first token of an expression. That of a call or an operator is in the middle of it.
    let rec exprStart (Expr(p, node)) : Pos =
        match node with
        | Call(f, Expr(_, Set items)) ->
            match items with
            | (Elem first | Spread first) :: _ -> min (exprStart f) (exprStart first)
            | _ -> exprStart f
        | Get(e, _)
        | Give(e, _)
        | Instantiate(e, _) -> exprStart e
        | _ -> p

    /// The place of the first token of a pattern. That of one with a default is its '='.
    let rec patStart (Pattern(p, node)) : Pos =
        match node with
        | PDefault(inner, _) -> patStart inner
        | _ -> p

    let stmtPos statement =
        match statement with
        | TypeDef(p, _, _, _)
        | Let(p, _, _)
        | Do(p, _) -> p

    /// Returns the types that a type is written with, without regard to scope.
    let typeParts (TypeX(_, t)) : TypeX list =
        match t with
        | TName(_, parts)
        | TOr parts
        | TNeeds(parts, _) -> parts
        | TBoth(a, b)
        | TWithout(a, b) -> [ a; b ]
        | TSet(elements, others) -> List.map snd elements @ Others.toList others
        | TParameters(elements, others) -> [ for _, _, _, part in elements -> part ] @ Others.toList others
        | TFn arrows -> arrows |> List.collect (fun a -> a.Input :: a.Output :: a.Needs)
        | TGeneric(_, part)
        | TGroup part -> [ part ]
        | TApply(part, arguments) -> part :: arguments
        | TForeign _
        | TLiteral _
        | TInsert _
        | THole -> []

    /// Returns the names that stand after '..' in the needs of a type, but not in those of its parts.
    let needVariables (TypeX(_, t)) : string list =
        match t with
        | TNeeds(_, variables) -> variables
        | TFn arrows -> arrows |> List.collect _.NeedVars
        | _ -> []

    /// Returns the names of other types that a type mentions.
    let rec typeNames (TypeX(_, node) as t) : Set<string> =
        let inner = typeParts t |> List.map typeNames |> Set.unionMany
        match node with
        | TName(name, _) -> inner.Add name
        | TGeneric(parameters, _) -> Set.difference inner (set parameters)
        | _ -> inner

    /// Returns the expressions that a template inserts into a type [7.2].
    let rec typeInsertions (TypeX(_, node) as t) : Expr list =
        match node with
        | TInsert e -> [ e ]
        | _ -> typeParts t |> List.collect typeInsertions

    /// The name of the parameter that a pattern or a service binds: '_port' is the parameter 'port', which the function
    /// does not use [3.10].
    let parameterName (name: string) = if name.Length > 1 && name[0] = '_' then name.Substring 1 else name

    /// Returns the names that a pattern defines, each with its place.
    let rec patNamed (Pattern(at, p)) : (Pos * string) list =
        match p with
        | PName n -> [ at, n ]
        | PAnn(Some n, _) -> [ at, n ]
        | PCon(_, q)
        | PDefault(q, _) -> patNamed q
        | PSet(subs, others) -> List.map snd subs @ Others.toList others |> List.collect patNamed
        | _ -> []

    /// Returns the names that a pattern defines.
    let patNames (pattern: Pattern) : string list = patNamed pattern |> List.map snd

    /// Returns the expressions that a template inserts into a pattern and its types [7.2].
    let rec patInsertions (Pattern(_, p)) : Expr list =
        match p with
        | PInsert e -> [ e ]
        | PAnn(_, t) -> typeInsertions t
        | PCon(_, q) -> patInsertions q
        | PDefault(q, _) -> patInsertions q
        | PSet(subs, others) -> List.map snd subs @ Others.toList others |> List.collect patInsertions
        | _ -> []

    /// Returns the default values of a pattern [4.16].
    let rec patDefaults (Pattern(_, p)) : Expr list =
        match p with
        | PDefault(_, value) -> [ value ]
        | PCon(_, q) -> patDefaults q
        | PSet(subs, _) -> subs |> List.collect (snd >> patDefaults)
        | _ -> []

    /// Returns the expressions that a template inserts into the parameters and the types of a branch.
    let private branchInsertions (b: Branch) : Expr list =
        patInsertions b.Pat @ (List.map snd b.Services @ Option.toList b.Result |> List.collect typeInsertions)

    /// Returns the expressions that a template inserts into the left side of a definition, or into a type.
    let private statementInsertions (statement: Stmt) : Expr list =
        match statement with
        | Let(_, p, _) -> patInsertions p
        | TypeDef(_, _, _, t) -> typeInsertions t
        | Do _ -> []

    /// Returns the direct subexpressions, without regard to scope.
    let children (Expr(_, n)) : Expr list =
        match n with
        | Lit _
        | Var _
        | External _ -> []
        | Set items -> items |> List.map (function Elem e | Field(_, e) | Spread e -> e)
        | Call(a, b)
        | Give(a, b) -> [ a; b ]
        | Fn(_, branches) ->
            branches
            |> List.collect (fun b -> branchInsertions b @ patDefaults b.Pat @ Option.toList b.Guard @ [ b.Body ])
        | Block(statements, last) ->
            [ for statement in statements do
                  yield! statementInsertions statement
                  match statement with
                  | Let(_, p, x) ->
                      yield! patDefaults p
                      yield x
                  | Do(_, x) -> yield x
                  | TypeDef _ -> ()
              yield last ]
        | Get(a, _)
        | Quote a
        | Unquote a -> [ a ]
        | Instantiate(a, arguments) -> a :: List.collect typeInsertions arguments
        | Macro(_, arguments, items) ->
            List.collect typeInsertions arguments @ [ for (Elem e | Field(_, e) | Spread e) in items -> e ]
        | Bind(_, args, _) -> args

    /// Returns the names that an expression uses but does not bind [3.10]. 'module_' tells which names denote
    /// modules, so that a qualified name such as 'm.x' is returned whole.
    let uses (module_: string -> bool) (expression: Expr) : Set<string> =
        /// 'around' has the names that are bound around each of the templates that contain the expression. What a template
        /// inserts is evaluated there.
        let rec walk (around: Set<string> list) (bound: Set<string>) (acc: Set<string>) (Expr(_, n) as e) =
            let inserted acc e =
                match around with
                | outside :: rest -> walk rest outside acc e
                | [] -> walk [] bound acc e
            let go = walk around
            match n with
            | Quote template -> walk (bound :: around) bound acc template
            | Unquote e -> inserted acc e
            | Var v -> if bound.Contains v then acc else acc.Add v
            | Get(Expr(_, Var m), KLab name) when (isNominal name || not (bound.Contains m)) && module_ m -> acc.Add $"{m}.{name}"
            | Macro(f, arguments, items) ->
                let acc = if bound.Contains f then acc else acc.Add f
                let acc = arguments |> List.collect typeInsertions |> List.fold inserted acc
                items |> List.fold (fun acc (Elem e | Field(_, e) | Spread e) -> go bound acc e) acc
            | Fn(_, branches) ->
                branches
                |> List.fold (fun acc b ->
                    let acc = List.fold inserted acc (branchInsertions b)
                    let inner = Set.union bound (Set.ofList (patNames b.Pat @ List.map fst b.Services))
                    let acc = List.fold (go inner) acc (patDefaults b.Pat)
                    let acc = match b.Guard with Some g -> go inner acc g | None -> acc
                    go inner acc b.Body) acc
            | Block(statements, last) ->
                let names =
                    statements
                    |> List.collect (function
                        | Let(_, p, _) -> patNames p
                        | TypeDef(_, n, _, _) when isNominal n -> [ n ]
                        | _ -> [])
                let inner = Set.union bound (Set.ofList names)
                let acc =
                    statements
                    |> List.fold (fun acc s ->
                        let acc = List.fold inserted acc (statementInsertions s)
                        match s with
                        | Let(_, p, x) -> go inner (List.fold (go inner) acc (patDefaults p)) x
                        | Do(_, x) -> go inner acc x
                        | TypeDef _ -> acc) acc
                go inner acc last
            | Instantiate(target, arguments) -> go bound (arguments |> List.collect typeInsertions |> List.fold inserted acc) target
            | _ -> List.fold (go bound) acc (children e)
        walk [] Set.empty Set.empty expression

    /// Returns the names that an expression uses but does not bind, without regard to modules.
    let free (expression: Expr) : Set<string> = uses (fun _ -> false) expression
