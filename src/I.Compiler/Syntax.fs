// SPDX-License-Identifier: GPL-3.0-or-later

/// The syntax tree and diagnostics. Macros observe these unions (see the encoding in Macro.fs),
/// so the case names are part of the language.
namespace I.Compiler

type Pos = { File: int; Line: int; Column: int }

/// A violation of a rule in SPEC.md. The rule number determines the diagnostic ID.
exception CompileError of rule: string * message: string * pos: Pos option

[<AutoOpen>]
module Errors =
    let fail rule pos message : 'a = raise (CompileError(rule, message, Some pos))
    /// Reports an error whose position the caller supplies later.
    let failHere rule message : 'a = raise (CompileError(rule, message, None))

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
    /// A public static method of a foreign region [6.4]. The linker creates it after macro expansion.
    | External of System.Reflection.MethodInfo
    /// Gives a region the i functions that it calls [6.4]. The linker creates it.
    | Bind of System.Reflection.MethodInfo * Expr list
    /// A syntax template [7.2].
    | Quote of Expr
    /// An insertion into a template [7.2].
    | Unquote of Expr
    /// A macro invocation [7.1]. Its arguments are written as those of a call, but cannot be spread.
    | Macro of string * Item list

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

and Pattern = Pattern of Pos * PatNode

and PatNode =
    /// An insertion into a pattern of a template [7.2].
    | PInsert of Expr
    | PName of string
    | PWild
    | PAnn of string option * TypeX
    | PLit of Lit
    | PCon of string * Pattern
    /// The subpatterns, whether `..` ignores the other keys, and the name pattern of `..name`, which binds the other
    /// positions as an array.
    | PSet of (Key * Pattern) list * bool * Pattern option
    /// A pattern with the value that it takes when its key is not there [4.16].
    | PDefault of Pattern * Expr

and TypeX = TypeX of Pos * TypeNode

and TypeNode =
    | TName of string * TypeX list
    /// The type of one value, written as that value [4.1].
    | TLiteral of Lit
    /// The elements, and the type T of `..T`: any number of further positions.
    | TSet of (Key * TypeX) list * TypeX option
    /// A list of needs that is not a set type, such as '(..N, #Timer)': only an argument for a parameter for needs
    /// can be written this way [4.6].
    | TNeeds of services: TypeX list * variables: string list
    /// The input of a function type that names parameters or leaves them out [4.16]: the key, the name, whether the
    /// key can be left out, and the type of each parameter, and the type T of `..T`.
    | TParameters of (Key * string option * bool * TypeX) list * TypeX option
    | TOr of TypeX list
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
    { Pos: Pos
      Alias: string option
      /// Exported names that are also used without the module name.
      Names: string list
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

module Ast =
    /// A name that starts with '#' denotes a nominal type and its constructor [4.2].
    let isNominal (name: string) = name.StartsWith '#'

    let exprPos (Expr(p, _)) = p
    let patPos (Pattern(p, _)) = p

    let stmtPos statement =
        match statement with
        | TypeDef(p, _, _, _)
        | Let(p, _, _)
        | Do(p, _) -> p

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
        | PSet(subs, _, rest) ->
            (subs |> List.collect (snd >> patNamed)) @ (rest |> Option.map patNamed |> Option.defaultValue [])
        | _ -> []

    /// Returns the names that a pattern defines.
    let patNames (pattern: Pattern) : string list = patNamed pattern |> List.map snd

    /// Returns the expressions that a template inserts into a pattern [7.2].
    let rec patInsertions (Pattern(_, p)) : Expr list =
        match p with
        | PInsert e -> [ e ]
        | PCon(_, q) -> patInsertions q
        | PDefault(q, _) -> patInsertions q
        | PSet(subs, _, rest) ->
            (subs |> List.collect (snd >> patInsertions)) @ (rest |> Option.map patInsertions |> Option.defaultValue [])
        | _ -> []

    /// Returns the default values of a pattern [4.16].
    let rec patDefaults (Pattern(_, p)) : Expr list =
        match p with
        | PDefault(_, value) -> [ value ]
        | PCon(_, q) -> patDefaults q
        | PSet(subs, _, _) -> subs |> List.collect (snd >> patDefaults)
        | _ -> []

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
            |> List.collect (fun b -> patInsertions b.Pat @ patDefaults b.Pat @ Option.toList b.Guard @ [ b.Body ])
        | Block(statements, last) ->
            (statements
             |> List.collect (function
                 | Let(_, p, x) -> patDefaults p @ [ x ]
                 | Do(_, x) -> [ x ]
                 | TypeDef _ -> []))
            @ [ last ]
        | Get(a, _)
        | Instantiate(a, _)
        | Quote a
        | Unquote a -> [ a ]
        | Macro(_, items) ->
            [ for item in items ->
                  match item with
                  | Elem e
                  | Field(_, e)
                  | Spread e -> e ]
        | Bind(_, args) -> args

    /// Returns the names that an expression uses but does not bind [3.10]. 'module_' tells which names denote
    /// modules, so that a qualified name such as 'm.x' is returned whole.
    let uses (module_: string -> bool) (expression: Expr) : Set<string> =
        let rec go (bound: Set<string>) (acc: Set<string>) (Expr(_, n) as e) =
            match n with
            | Var v -> if bound.Contains v then acc else acc.Add v
            | Get(Expr(_, Var m), KLab name) when not (bound.Contains m) && module_ m -> acc.Add $"{m}.{name}"
            | Macro(f, items) ->
                let acc = if bound.Contains f then acc else acc.Add f
                items |> List.fold (fun acc (Elem e | Field(_, e) | Spread e) -> go bound acc e) acc
            | Fn(_, branches) ->
                branches
                |> List.fold (fun acc b ->
                    // An insertion is evaluated outside the branch.
                    let acc = List.fold (go bound) acc (patInsertions b.Pat)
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
                        match s with
                        | Let(_, p, x) -> go inner (List.fold (go inner) acc (patDefaults p)) x
                        | Do(_, x) -> go inner acc x
                        | TypeDef _ -> acc) acc
                go inner acc last
            | _ -> List.fold (go bound) acc (children e)
        go Set.empty Set.empty expression

    /// Returns the names that an expression uses but does not bind, without regard to modules.
    let free (expression: Expr) : Set<string> = uses (fun _ -> false) expression
