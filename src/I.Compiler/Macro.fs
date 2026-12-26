// SPDX-License-Identifier: GPL-3.0-or-later

/// Section 7 of SPEC.md: syntax as values, templates, and the calls that the compiler makes. Expansion precedes type checking.
module I.Compiler.Macro

// The F# reflection functions represent None as null, so this file cannot satisfy the nullness checker.
#nowarn "3261" "3262" "3264"

open System
open System.Collections.Generic
open System.Globalization
open System.Reflection
open System.Threading.Tasks
open Microsoft.FSharp.Reflection

[<Literal>]
let private Fresh = "#?"

/// The kind of the syntax of a type that an invocation gives: the type, and the definitions of those that it names [7.2].
[<Literal>]
let private Given = "Type"

/// A syntax tree in the form that a macro sees, or an expression that a template inserts.
type private Syntax =
    | Node of kind: string * text: string * kids: Syntax list
    | Insert of Expr
    /// Syntax with the place where it is written. A macro does not see the place.
    | At of Pos * Syntax

/// The kind of syntax that reports an error, with its message. The rule can follow, which is otherwise that of languages.
[<Literal>]
let private Mistake = "Error"

/// The places of the arguments of a macro, by the identity of the values that the macro receives for them. What the
/// macro puts into its result as it is keeps its place, for the errors in it.
type private Places = Collections.Concurrent.ConcurrentDictionary<obj, Pos>

// ---- the encoding, derived from the unions in Syntax.fs ----

let private isList (t: Type) = t.IsGenericType && t.GetGenericTypeDefinition() = typedefof<int list>

/// A case of a union, or a record or a tuple, which have one case: how its values are taken apart and put together.
type private Case =
    { Name: string
      Fields: Type list
      Read: obj -> obj[]
      Make: obj[] -> obj }

/// The cases of a type, and the index of the case of a value.
type private Layout = { Cases: Case[]; Tag: obj -> int }

let private layouts = Collections.Concurrent.ConcurrentDictionary<Type, Layout>()

/// Reflection is slow, so it runs once for each type.
let private layoutOf (t: Type) : Layout =
    let types (properties: PropertyInfo[]) = [ for p in properties -> p.PropertyType ]
    layouts.GetOrAdd(t, fun t ->
        if FSharpType.IsTuple t then
            { Tag = fun _ -> 0
              Cases =
                [| { Name = "Tuple"
                     Fields = List.ofArray (FSharpType.GetTupleElements t)
                     Read = FSharpValue.PreComputeTupleReader t
                     Make = FSharpValue.PreComputeTupleConstructor t } |] }
        elif FSharpType.IsRecord t then
            { Tag = fun _ -> 0
              Cases =
                [| { Name = (t.Name.Split '`')[0]
                     Fields = types (FSharpType.GetRecordFields t)
                     Read = FSharpValue.PreComputeRecordReader t
                     Make = FSharpValue.PreComputeRecordConstructor t } |] }
        else
            { Tag = FSharpValue.PreComputeUnionTagReader t
              Cases =
                [| for case in FSharpType.GetUnionCases t ->
                       { Name = case.Name
                         Fields = types (case.GetFields())
                         Read = FSharpValue.PreComputeUnionReader case
                         Make = FSharpValue.PreComputeUnionConstructor case } |] })

/// What syntax does not show: a place, and the constructors that the module of a foreign function can use.
let private isHidden (t: Type) = t = typeof<Pos> || t = typeof<Map<string, string>>

let rec private encode (value: obj) (t: Type) : Syntax =
    if t = typeof<string> then Node("String", value :?> string, [])
    elif t = typeof<int> then Node("Int", string (value :?> int), [])
    elif t = typeof<int64> then Node("Int", string (value :?> int64), [])
    elif t = typeof<double> then Node("Float", (value :?> double).ToString("R", CultureInfo.InvariantCulture), [])
    elif t = typeof<bool> then Node("Bool", string (value :?> bool), [])
    elif t = typeof<Expr> then
        match value :?> Expr with
        | Expr(_, Unquote inserted) -> Insert inserted
        // A literal is a single node: Syntax("Int", "1", []).
        | Expr(at, Lit literal) -> At(at, encode (box literal) typeof<Lit>)
        | Expr(at, node) -> At(at, encode (box node) typeof<Node>)
    elif t = typeof<Lit> then
        match value :?> Lit with
        | LInt n -> Node("Int", string n, [])
        | LFloat f -> Node("Float", f.ToString("R", CultureInfo.InvariantCulture), [])
        | LStr s -> Node("String", s, [])
    elif t = typeof<Pattern> then
        match value :?> Pattern with
        | Pattern(_, PInsert inserted) -> Insert inserted
        | Pattern(at, node) -> At(at, encode (box node) typeof<PatNode>)
    elif t = typeof<TypeX> then
        match value :?> TypeX with
        | TypeX(_, TInsert inserted) -> Insert inserted
        | TypeX(at, node) -> At(at, encode (box node) typeof<TypeNode>)
    elif t = typeof<MethodInfo> then Node("String", Languages.NameOf(value :?> MethodInfo), [])
    elif isList t then
        let element = t.GetGenericArguments()[0]
        Node("List", "", [ for item in (value :?> Collections.IEnumerable) -> encode item element ])
    else
        let layout = layoutOf t
        let case = layout.Cases[layout.Tag value]
        let node =
            match case.Read value, case.Fields with
            // A case that holds one string, such as Var, keeps it in the text of the node.
            | [| :? string as s |], [ _ ] -> Node(case.Name, s, [])
            | values, types ->
                Node(case.Name, "", [ for v, vt in Seq.zip values types do if not (isHidden vt) then yield encode v vt ])
        match value with
        | :? Stmt as statement -> At(Ast.stmtPos statement, node)
        | _ -> node

exception private Malformed

/// 'pos' is the place of syntax that has none of its own.
let rec private decode (pos: Pos) (t: Type) (syntax: Syntax) : obj =
    match syntax with
    | At(at, inner) -> decode at t inner
    | Insert _ -> raise Malformed
    | Node(kind, text, kids) ->
    let expect k = if kind <> k then raise Malformed
    let fields (types: Type list) =
        let wanted = types |> List.filter (isHidden >> not)
        if wanted.Length <> kids.Length then raise Malformed
        let mutable rest = kids
        [| for ft in types do
               if ft = typeof<Pos> then yield box pos
               elif isHidden ft then yield box Map.empty<string, string>
               else
                   yield decode pos ft rest.Head
                   rest <- rest.Tail |]
    let number (parse: string -> bool * 'a) =
        match parse text with
        | true, v -> box v
        | _ -> raise Malformed
    if t = typeof<string> then
        expect "String"
        box text
    elif t = typeof<int> then
        expect "Int"
        number Int32.TryParse
    elif t = typeof<int64> then
        expect "Int"
        number Int64.TryParse
    elif t = typeof<double> then
        expect "Float"
        number (fun s -> Double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture))
    elif t = typeof<bool> then
        expect "Bool"
        number Boolean.TryParse
    elif t = typeof<Lit> then
        box (
            match kind with
            | "Int" -> LInt(number Int64.TryParse :?> int64)
            | "Float" -> LFloat(number (fun s -> Double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture)) :?> double)
            | "String" -> LStr text
            | _ -> raise Malformed)
    elif t = typeof<Node> && (kind = "Int" || kind = "Float" || kind = "String") then
        box (Node.Lit(decode pos typeof<Lit> syntax :?> Lit))
    elif t = typeof<Expr> then box (Expr(pos, decode pos typeof<Node> syntax :?> Node))
    // A name inserted into a pattern is the pattern that binds it.
    elif t = typeof<Pattern> && kind = "Var" then box (Pattern(pos, PName text))
    elif t = typeof<Pattern> then box (Pattern(pos, decode pos typeof<PatNode> syntax :?> PatNode))
    elif t = typeof<TypeX> && kind = Given && not kids.IsEmpty then decode pos t kids.Head
    elif t = typeof<TypeX> then box (TypeX(pos, decode pos typeof<TypeNode> syntax :?> TypeNode))
    elif t = typeof<MethodInfo> then
        expect "String"
        match Languages.MethodOf text with
        | Some found -> box found
        | None -> raise Malformed
    elif isList t then
        expect "List"
        let element = t.GetGenericArguments()[0]
        let union = (layoutOf t).Cases
        List.foldBack (fun item tail -> union[1].Make [| decode pos element item; tail |]) kids (union[0].Make [||])
    else
        match (layoutOf t).Cases |> Array.tryFind (fun case -> case.Name = kind) with
        | Some case when case.Fields = [ typeof<string> ] -> case.Make [| box text |]
        | Some case -> case.Make(fields case.Fields)
        | None -> raise Malformed

// ---- templates [7.2] ----

/// Returns the names that the template itself binds. They must not capture names of the caller [7.3].
let rec private bound (s: Syntax) : string seq =
    match s with
    | Insert _ -> Seq.empty
    | At(_, inner) -> bound inner
    | Node(kind, text, kids) ->
        seq {
            match kind, kids with
            | "PName", _ -> yield text
            | "PAnn", Node("Some", n, _) :: _ -> yield n
            | _ -> ()
            for k in kids do yield! bound k
        }

let rec private rename (names: HashSet<string>) (s: Syntax) : Syntax =
    match s with
    | Insert _ -> s
    | At(at, inner) -> At(at, rename names inner)
    | Node(("Var" | "PName") as kind, name, []) when names.Contains name -> Node(kind, name + Fresh, [])
    | Node("PAnn", text, [ Node("Some", name, []); typeSyntax ]) when names.Contains name ->
        Node("PAnn", text, [ Node("Some", name + Fresh, []); typeSyntax ])
    | Node(kind, text, kids) -> Node(kind, text, List.map (rename names) kids)

/// Builds the expression that constructs the syntax of a template.
let rec private build (lower: Expr -> Expr) (pos: Pos) (s: Syntax) : Expr =
    match s with
    | Insert e -> lower e
    | At(_, inner) -> build lower pos inner
    | Node(kind, text, kids) ->
        let literal (v: string) = Elem(Expr(pos, Lit(LStr v)))
        let items = [ for k in kids -> Elem(build lower pos k) ]
        let kids = Expr(pos, Call(Expr(pos, Var "%array"), Expr(pos, Set items)))
        Expr(pos, Call(Expr(pos, Var "%Syntax"), Expr(pos, Set [ literal kind; literal text; Elem kids ])))

// ---- a walk over the tree ----

/// Rebuilds a tree. 'f' replaces an expression, or returns None to visit its parts. 'scope' has the names that functions
/// and blocks around the expression bind.
let rec private map (f: Set<string> -> Expr -> Expr option) (scope: Set<string>) (e: Expr) : Expr =
    match f scope e with
    | Some replacement -> replacement
    | None ->
        let (Expr(p, node)) = e
        let go = map f scope
        let node =
            match node with
            | Lit _
            | Var _
            | External _
            | Bind _ -> node
            | Set items ->
                Node.Set(items |> List.map (function
                    | Elem x -> Elem(go x)
                    | Field(l, x) -> Field(l, go x)
                    | Spread x -> Spread(go x)))
            | Call(a, b) -> Call(go a, go b)
            | Give(a, b) -> Give(go a, go b)
            | Instantiate(a, arguments) -> Instantiate(go a, arguments)
            | Get(a, k) -> Get(go a, k)
            | Fn(parameters, branches) ->
                Fn(parameters,
                   [ for b in branches ->
                       let scope = Set.union scope (set (parameters @ Ast.patNames b.Pat @ List.map fst b.Services))
                       { b with
                           Pat = mapPattern f scope b.Pat
                           Guard = Option.map (map f scope) b.Guard
                           Body = map f scope b.Body } ])
            | Block(statements, last) ->
                let bound =
                    [ for statement in statements do
                          match statement with
                          | Let(_, pattern, _) -> yield! Ast.patNames pattern
                          | TypeDef(_, name, _, _) -> yield name
                          | Do _ -> () ]
                let scope = Set.union scope (set bound)
                Block(List.map (mapStmt f scope) statements, map f scope last)
            | Quote a -> Quote(go a)
            | Unquote a -> Unquote(go a)
            | Macro(n, types, items) ->
                Macro(n, types,
                    items
                    |> List.map (function
                        | Elem x -> Elem(go x)
                        | Field(l, x) -> Field(l, go x)
                        | Spread x -> Spread(go x)))
        Expr(p, node)

and private mapStmt f scope s =
    match s with
    | TypeDef _ -> s
    | Let(p, pattern, e) -> Let(p, mapPattern f scope pattern, map f scope e)
    | Do(p, e) -> Do(p, map f scope e)

and private mapPattern f scope (Pattern(at, node) as p) =
    let go = mapPattern f scope
    match node with
    | PInsert x -> Pattern(at, PInsert(map f scope x))
    | PCon(name, q) -> Pattern(at, PCon(name, go q))
    | PDefault(q, value) -> Pattern(at, PDefault(go q, map f scope value))
    | PSet(subs, others) -> Pattern(at, PSet([ for k, q in subs -> k, go q ], Others.map go others))
    | _ -> p

/// Replaces each template with the expression that constructs its syntax.
let rec private lowerQuotes (_: Set<string>) (Expr(p, node)) : Expr option =
    match node with
    | Quote template ->
        let syntax = encode (box template) typeof<Expr>
        let names = HashSet<string>(bound syntax)
        Some(build (map lowerQuotes Set.empty) p (rename names syntax))
    | _ -> None

// ---- expansion [7.1] ----

let private syntaxShape = I.Runtime.Shape.Get(Emit.SyntaxNumber, "#Syntax", 3, "")

let rec private toValue (places: Places) (s: Syntax) : obj =
    match s with
    | Node(kind, text, kids) ->
        let kids = [| for k in kids -> toValue places k |]
        box (I.Runtime.SetValue(syntaxShape, [| box kind; box text; box kids |]))
    | At(at, inner) ->
        let value = toValue places inner
        places[value] <- at
        value
    | Insert _ -> failwith "Syntax values have no insertions."

let rec private ofValue (places: Places) (serial: int) (value: obj) : Syntax =
    let node = value :?> I.Runtime.SetValue
    let text = (node.Fields[1] :?> string).Replace(Fresh, "#" + string serial)
    let syntax = Node(node.Fields[0] :?> string, text, [ for k in (node.Fields[2] :?> obj[]) -> ofValue places serial k ])
    match places.TryGetValue value with
    | true, at -> At(at, syntax)
    | _ -> syntax

/// Syntax without the errors that it reports: an element of a list that is one is left out, and any other is unknown.
let rec private withoutErrors (report: Pos -> string option -> string -> unit) (pos: Pos) (s: Syntax) : Syntax =
    let rec isError s = match s with At(_, inner) -> isError inner | Node(Mistake, _, _) -> true | _ -> false
    match s with
    | At(at, inner) -> At(at, withoutErrors report at inner)
    | Insert _ -> s
    | Node(Mistake, message, kids) ->
        report pos (match kids with Node("String", rule, _) :: _ -> Some rule | _ -> None) message
        Node("Var", Broken, [])
    | Node(kind, text, kids) ->
        let left = [ for kid in kids -> kid, withoutErrors report pos kid ]
        Node(kind, text, [ for kid, sound in left do if kind <> "List" || not (isError kid) then yield sound ])

/// Checks the properties that the parser guarantees and that later passes rely on.
let rec private validate (pos: Pos) (e: Expr) =
    let (Expr(_, node)) = e
    let invalid () = fail "7.1" pos "The macro returned syntax that is not a valid expression."
    match node with
    | Quote _
    | Unquote _ -> invalid ()
    | Fn(_, branches) ->
        if branches.IsEmpty then invalid ()
        for b in branches do
            match b.Pat with
            | Pattern(_, PSet _) -> ()
            | _ -> invalid ()
    | Call(_, argument) ->
        match argument with
        | Expr(_, Set _) -> ()
        | _ -> invalid ()
    | _ -> ()
    List.iter (validate pos) (Ast.children e)

/// A name that a definition can have, also one that a template has renamed, or that is of a module.
let private definable =
    Text.RegularExpressions.Regex @"^(_?[a-z][a-z0-9_]*|_|#?[A-Z][A-Za-z0-9]*)(#\d+)?(~.+)?$"

/// The same for definitions.
let private validateDefinition (pos: Pos) (statement: Stmt) =
    let define (name: string) =
        if not (definable.IsMatch name) then fail "7.1" pos $"'{name}' is not a valid name."
    match statement with
    | Let(_, pattern, value) ->
        List.iter define (Ast.patNames pattern)
        match value with
        | Expr(_, (External _ | Bind _)) -> ()
        | _ -> validate pos value
    | TypeDef(_, name, _, _) -> define name
    | Do(_, Expr(_, Macro _)) -> ()
    | Do _ -> fail "7.1" pos "The macro returned an expression where only definitions can appear."

/// The expression that has a value of 'Data' [7.1]. 'constructor' tells the name of a constructor by its number.
let rec private written (pos: Pos) (constructor: int -> string) (value: obj) : Expr =
    let at (node: Node) = Expr(pos, node)
    let go = written pos constructor
    match value with
    | :? int64 as n -> at (Lit(LInt n))
    // No literal is this value, which does not equal itself.
    | :? double as d when Double.IsNaN d ->
        at (Call(at (Var "/"), at (Node.Set [ Elem(at (Lit(LFloat 0.0))); Elem(at (Lit(LFloat 0.0))) ])))
    | :? double as d -> at (Lit(LFloat d))
    | :? string as text -> at (Lit(LStr text))
    | :? (obj[]) as items -> at (Call(at (Var "%array"), at (Node.Set [ for item in items -> Elem(go item) ])))
    | :? I.Runtime.SetValue as data ->
        let shape = data.Shape
        let items =
            [ for i in 0 .. shape.Count - 1 ->
                  let part = go data.Fields[i]
                  if i < shape.Positions then Elem part else Field(shape.Labels[i - shape.Positions], part) ]
        if shape.ConstructorId = 0 then at (Node.Set items)
        else at (Call(at (Var(constructor shape.ConstructorId)), at (Node.Set items)))
    | :? I.Runtime.Bytes as bytes ->
        // One character for each byte, because an assembly can hold a long text as one constant.
        let text = String(Array.map char (bytes.Memory.ToArray()))
        let read = nonNull (typeof<I.Runtime.Conversions>.GetMethod "BytesOfText")
        at (Call(at (External(read, true, Map.empty)), at (Node.Set [ Elem(at (Lit(LStr text))) ])))
    | _ -> invalidArg "value" "The value is not data."

/// What the function of an invocation makes of an argument [7.1].
type Receives =
    /// The parameter has the type '#Syntax'.
    | Itself
    /// The parameter takes the value. The function tells whether it takes every value of 'Int', 'Float', or 'String'.
    | Its of (string -> bool)

/// The function of an invocation.
type Callee =
    { /// The function has type parameters.
      IsGeneric: bool
      /// What the parameter for a key receives.
      Receives: Key -> Receives }

/// Definitions that the compiler has checked, so that it can call their functions while the program compiles.
type Definitions =
    { Callee: string -> Callee
      /// Checks a function that makes a call. The result is the type of what it returns, or none if that is syntax, and
      /// whether the call needs services that the library provides.
      Check: Expr -> TypeX option * bool
      /// The value of an expression.
      Value: Expr -> obj
      /// The name of a constructor by its number, if the top level of a module defines it.
      Constructor: int -> string option }

/// The analysis that runs a call is not wanted any more, which ends it without an error.
type Outdated() =
    inherit OperationCanceledException("The analysis is not wanted any more.")

/// What the compiler gives the expander of a module.
type Host =
    { /// Checks definitions, for an invocation at a place.
      Define: Stmt list -> Pos -> Definitions
      /// The definitions of the types that every program has.
      Basics: Stmt list
      /// Whether every program has a name.
      IsBuiltin: string -> bool
      /// The function of the library that makes a call which needs services.
      Provider: string
      /// Where the relative paths start that a call of the module reads.
      Directory: string
      /// Takes note of a path that a call is about to read.
      Note: string -> unit
      /// Runs what a call does while the program compiles, as long as the caller of the compiler waits.
      Evaluate: (unit -> Task<obj>) -> obj }

/// A function that an invocation calls while the program compiles, given its arguments and the service '#Compiler'.
type private Target = I.Runtime.SetValue -> I.Runtime.SetValue -> Task<obj>

let private withoutServices (f: obj) : Target =
    fun arguments compiler -> (f :?> I.Runtime.Function).Invoke(arguments, I.Runtime.Services.Add(null, compiler))

/// What is wrong with a text that '#Compiler' reads: the place, the rule, and the message.
type Mistakes = (Pos * string * string) list

/// Reads a text in a language of .NET for a call, given the name of the language, its options, and the text.
type Compile = string * string * string -> Result<Stmt list, Mistakes>

/// A call has no place for the definitions of another language if its result is an expression.
let private compilesNothing: Compile =
    fun _ -> invalidOp "'compile' gives definitions, which can only appear at the top level of a file."

let private compilerShape = I.Runtime.Shape.Get(Emit.Numbers["#Compiler"], "#Compiler", 0, "at\ncompile\nparse")

/// The text of a region in its file.
type Written =
    { /// Finds a line and a column of the text.
      Find: int -> int -> Pos
      /// Receives each text that was parsed as i, with the place where it starts.
      Note: Pos * string -> unit }

/// The service '#Compiler' of a call at a place [7.1]. If the call is not a region, everything is at the place of the call.
let private compilerFor (places: Places) (pos: Pos) (region: Written option) (compile: Compile) : I.Runtime.SetValue =
    let place (line: int) (column: int) =
        match region with
        | Some written -> written.Find line column
        | None -> pos
    let provided (call: obj[] -> obj) =
        { new I.Runtime.Function() with
            member _.Invoke(arguments, _) = Task.FromResult(call arguments.Fields) }
    let number (value: obj) = int (value :?> int64)
    let mistakes (found: Mistakes) =
        Node("List", "", [ for at, rule, message in found -> At(at, Node(Mistake, message, [ Node("String", rule, []) ])) ])
    let at (fields: obj[]) =
        // An equal value of its own, because the place is that of the value.
        let node = fields[0] :?> I.Runtime.SetValue
        let copy = I.Runtime.SetValue(node.Shape, node.Fields)
        places[copy] <- place (number fields[1]) (number fields[2])
        box copy
    let compile (fields: obj[]) =
        match compile (string fields[0], string fields[1], string fields[2]) with
        | Ok statements -> toValue places (encode (box statements) typeof<Stmt list>)
        | Error found -> toValue places (mistakes found)
    let parse (fields: obj[]) =
        let from = place (number fields[1]) (number fields[2])
        let read () =
            // The text stands where it is in the file, so that the parser counts its places from there.
            let before = String('\n', from.Line - 1) + String(' ', from.Column - 1)
            encode (box (Parser.parseText from.File (before + string fields[0]))) typeof<Stmt list>
        let rec placed s =
            match s with
            | At(at, inner) -> At((if region.IsSome then at else pos), placed inner)
            | Node(kind, text, kids) -> Node(kind, text, List.map placed kids)
            | Insert _ -> s
        region |> Option.iter (fun written -> written.Note(from, string fields[0]))
        let syntax =
            try placed (read ())
            with CompileError(rule, message, at) -> mistakes [ (if region.IsSome then defaultArg at pos else pos), rule, message ]
        toValue places syntax
    I.Runtime.SetValue(compilerShape, [| provided at; provided compile; provided parse |])

/// A set with values by position.
let private positions (values: obj[]) = I.Runtime.SetValue(I.Runtime.Shape.Get(0, "", values.Length, ""), values)

/// A function of a module that an invocation has called.
type private Called =
    { Definitions: Definitions
      Callee: Callee
      Function: Lazy<Target>
      /// What 'Check' tells for each way that the arguments are given: how many types there are, how many arguments by
      /// position, which by name, and the type of each argument.
      Results: Dictionary<struct (int * int * string * string), TypeX option * bool> }

/// An argument of an invocation.
type private Argument =
    | Value of Expr
    /// The syntax of a type.
    | Type of TypeX

/// Expands the templates and the macro invocations of a module. 'imported' has the expanders of all modules on which the
/// module depends, in the order in which these are evaluated, and 'constructors' the names of the nominal types whose
/// constructors the module exports.
/// Whether a definition names a constructor or a type in a pattern that could not be found. The checker does not check such
/// a pattern, so nothing can be compiled from it.
let private hasBrokenPattern (pattern: Pattern) (value: Expr) : bool =
    let rec broken (Pattern(_, node)) =
        match node with
        | PCon(name, inner) -> name = Broken || broken inner
        | PAnn(_, annotated) -> Ast.typeNames annotated |> Seq.contains Broken
        | PDefault(inner, _) -> broken inner
        | PSet(elements, others) -> List.exists (snd >> broken) elements || List.exists broken (Others.toList others)
        | _ -> false
    let rec within (Expr(_, node) as e) =
        match node with
        | Fn(_, branches) when branches |> List.exists (fun b -> broken b.Pat) -> true
        | Block(statements, _) when statements |> List.exists (function Let(_, p, _) -> broken p | _ -> false) -> true
        | _ -> Ast.children e |> List.exists within
    broken pattern || within value

type Expander(faults: Faults, host: Host, imported: Expander list, constructors: Set<string>, statements: Stmt list) =
    let statements = statements |> List.map (mapStmt lowerQuotes Set.empty)
    let definitions = Dictionary<string, Stmt>()
    let types = Dictionary<string, Stmt>()
    do
        for s in statements do
            match s with
            | Let(_, p, _) -> for n in Ast.patNames p do definitions[n] <- s
            | TypeDef(_, name, _, _) -> types[name] <- s
            | Do _ -> ()
    /// The functions that invocations have called.
    let called = Dictionary<string, Called>()
    /// Those that need services, also of other modules.
    let provided = Dictionary<string, Definitions * Target>()
    let expanded = Dictionary<Stmt, Stmt>(HashIdentity.Reference)
    let expanding = HashSet<Stmt>(HashIdentity.Reference)
    let mutable serial = 0
    let mutable depth = 0

    /// The statements of the module, without templates and macro invocations.
    member x.Statements : Stmt list = List.map x.Statement statements

    member private _.Defines(name: string) = definitions.ContainsKey name

    /// Whether an invocation in the module can name this function.
    member x.Knows(name: string) = x :: imported |> List.exists (fun e -> e.Defines name)

    /// The definition of a type of the module, and whether another module can use it: not that of a nominal type whose
    /// constructor is not exported [3.14].
    member private x.TypeFor(user: Expander, name: string) : (Stmt * bool) option =
        match types.TryGetValue name with
        | true, found -> Some(found, not (Ast.isNominal name) || obj.ReferenceEquals(x, user) || constructors.Contains name)
        | _ -> None

    /// A statement of the module, expanded.
    member private x.Statement(s: Stmt) : Stmt =
        match expanded.TryGetValue s with
        | true, result -> result
        | _ ->
            if not (expanding.Add s) then
                fail "7.1" (Ast.stmtPos s) "A macro cannot depend on a definition that uses that macro."
            try
                let result = mapStmt x.Replace Set.empty s
                expanded[s] <- result
                result
            finally
                expanding.Remove s |> ignore

    member private x.Replace (scope: Set<string>) (Expr(p, node)) : Expr option =
        match node with
        | Macro(Broken, _, _) -> Some(Expr(p, Var Broken))
        | Macro(name, types, arguments) ->
            let outer = depth
            let otherwise () =
                depth <- outer
                Expr(p, Var Broken)
            Some(faults.Attempt(otherwise, fun () -> x.Invoke(scope, p, name, types, arguments)))
        | _ -> None

    /// Returns the definitions that names need, in the order in which they are evaluated, with their macros expanded.
    /// Types are always among them, because they cost little. What needs a definition with an error does not run.
    member private x.Needed(names: string list, pos: Pos) : Stmt list =
        let expanders = imported @ [ x ]
        let needed = HashSet<Stmt>(HashIdentity.Reference)
        let pending = Stack<string>(names)
        let need (s: Stmt) =
            match s with
            | Let(_, pattern, value) when needed.Add s ->
                if hasBrokenPattern pattern value then giveUp pos
                for n in Ast.free value do pending.Push n
            | _ -> ()
        while pending.Count > 0 do
            let name = pending.Pop()
            if name = Broken then giveUp pos
            // A value that the macro constructs can be shown [5.8].
            if Ast.isNominal name then pending.Push(Modules.beside name Modules.sourceFunction)
            match expanders |> List.tryFind (fun e -> e.Defines name) with
            | Some owner ->
                let s = owner.Expanded name
                need s
                Option.iter need (owner.Binding s)
            | None -> ()
        [ for e in expanders do
              for s in e.Known do
                  match s with
                  | TypeDef _ -> yield s
                  | _ when needed.Contains s -> yield s
                  | _ -> () ]

    /// The definition of a name of the module, expanded.
    member private x.Expanded(name: string) : Stmt = x.Statement definitions[name]

    /// The statement that gives a region the i functions that it calls, if the definition is that of a function of such a
    /// region [6.4].
    member private x.Binding(definition: Stmt) : Stmt option =
        match definition with
        | Let(_, _, Expr(_, External(method', _, _))) ->
            statements
            |> List.tryFind (function
                | Let(_, _, Expr(_, Bind(binder, _, _))) -> binder.Module = method'.Module
                | _ -> false)
            |> Option.map x.Statement
        | _ -> None

    /// The statements that are expanded already, and the types.
    member private _.Known : Stmt seq =
        seq {
            for s in statements do
                match s, expanded.TryGetValue s with
                | TypeDef _, _ -> yield s
                | _, (true, result) -> yield result
                | _ -> ()
        }

    /// The argument of an invocation, to be evaluated while the program compiles.
    member private x.Early(name: string, scope: Set<string>, argument: Expr) : Expr =
        let expression = map x.Replace scope argument
        for used in Ast.free expression do
            if scope.Contains used then
                fail "7.1" (Ast.exprPos argument)
                    ($"The argument of '@{name}' is evaluated while the program compiles, when '{used}' has no value yet. "
                     + "Only a parameter of type '#Syntax' takes an argument as it is written.")
        expression

    /// The syntax of a type that an invocation gives, with the definitions of the types that it mentions, itself or through
    /// another one [7.2]. A name that is not of the top level has no definition there.
    member private x.Syntax(scope: Set<string>, t: TypeX) : Syntax =
        let found = List<Stmt>()
        let seen = HashSet<string>(scope)
        let basic name = host.Basics |> List.tryFind (function TypeDef(_, other, _, _) -> other = name | _ -> false)
        let rec visit (parameters: Set<string>) (TypeX(at, node) as t) =
            match node with
            | TName(name, _) when not (parameters.Contains name) && seen.Add name ->
                match x :: imported |> List.tryPick (fun e -> e.TypeFor(x, name)), basic name with
                | Some(TypeDef(_, _, own, body) as definition, true), _
                | None, Some(TypeDef(_, _, own, body) as definition) ->
                    found.Add definition
                    visit (set own) body
                | None, None when name = Broken -> giveUp at
                | None, None when not (host.IsBuiltin name) -> fail "3.10" at $"The type '{name}' is not defined."
                | _ -> ()
            | _ -> ()
            let parameters = match node with TGeneric(own, _) -> Set.union parameters (set own) | _ -> parameters
            for part in Ast.typeParts t do visit parameters part
        visit Set.empty t
        let definitions = [ for definition in found -> encode (box definition) typeof<Stmt> ]
        Node(Given, "", [ encode (box t) typeof<TypeX>; Node("List", "", definitions) ])

    /// The function of the module with this name, for an invocation at a place.
    member private x.Called(name: string, pos: Pos) : Called =
        match called.TryGetValue name with
        | true, found -> found
        | _ ->
            let definitions = host.Define (x.Needed([ name ], pos)) pos
            let found =
                { Definitions = definitions
                  Callee = definitions.Callee name
                  Function = lazy withoutServices (definitions.Value(Expr(pos, Var name)))
                  Results = Dictionary() }
            called[name] <- found
            found

    /// A function of the top level that needs services, for the invocations in the module.
    member private x.Provided(name: string, pos: Pos) : Definitions * Target =
        match provided.TryGetValue name with
        | true, found -> found
        | _ ->
            let found = x.Provide([ name ], Expr(pos, Var name), pos)
            provided[name] <- found
            found

    /// Gives a function the services that it needs, which the library provides [7.1]. 'names' are those that the function
    /// mentions. All of it is compiled together, because the number of a constructor is that of one compilation.
    member private x.Provide(names: string list, value: Expr, pos: Pos) : Definitions * Target =
        let definitions = host.Define (x.Needed(host.Provider :: names, pos)) pos
        let both = definitions.Value(Expr(pos, Node.Set [ Elem value; Elem(Expr(pos, Var host.Provider)) ])) :?> I.Runtime.SetValue
        let target, provider = both.Fields[0] :?> I.Runtime.Function, both.Fields[1] :?> I.Runtime.Function
        let note =
            { new I.Runtime.Function() with
                member _.Invoke(arguments, _) =
                    host.Note(string arguments.Fields[0])
                    Task.FromResult(box (positions [||])) }
        let permission =
            let number = Emit.Numbers["#Foreign"]
            I.Runtime.Services(number, I.Runtime.SetValue(I.Runtime.Shape.Get(number, "#Foreign", 0, ""), [||]), null)
        definitions,
        fun arguments compiler ->
            let body =
                { new I.Runtime.Function() with
                    member _.Invoke(_, services) = target.Invoke(arguments, I.Runtime.Services.Add(services, compiler)) }
            provider.Invoke(positions [| host.Directory; note; body |], permission)

    /// Prepares a call of a function of the module. 'caller' has the invocation, whose arguments by name are the last ones,
    /// with their 'labels' in the order in which a set keeps them. Returns a function with the arguments that it takes when it
    /// runs, each with its type, and what tells the result.
    member private x.Prepare
        (caller: Expander, scope: Set<string>, pos: Pos, name: string, types: TypeX list, labels: string list, arguments: Expr list)
        : Target * I.Runtime.Shape * (string * Argument) list * Definitions * TypeX option =
        let called = x.Called(name, pos)
        let isGeneric = called.Callee.IsGeneric
        // The types that the function has no parameters for are arguments, before the others.
        let arguments = (if isGeneric then [] else List.map Type types) @ List.map Value arguments
        let count = arguments.Length - labels.Length
        let keys = [ for i in 0 .. count - 1 -> KPos i ] @ [ for label in labels -> KLab label ]
        /// The type of each argument that can be given when the call runs. Its value is known without that of another name.
        let found =
            [ for key, argument in List.zip keys arguments ->
                  match called.Callee.Receives key, argument with
                  | Itself, _ -> Some "#Syntax"
                  | Its takes, Value(Expr(_, Lit l)) ->
                      let name = match l with LInt _ -> "Int" | LFloat _ -> "Float" | LStr _ -> "String"
                      if takes name then Some name else None
                  | Its _, Value _ -> None
                  | Its _, Type(TypeX(at, _)) ->
                      fail "7.1" at $"'{name}' has no type parameter, and no parameter of type '#Syntax' for this type." ]
        let early = [ for t, argument in List.zip found arguments do match t, argument with None, Value e -> yield caller.Early(name, scope, e) | _ -> () ]
        // (p0 : #Syntax, p1 : Int) { name(p0, side + 1, label = p1) }, so that the type checker checks the function and its
        // arguments.
        let wrapper () =
            let mutable rest = early
            let given =
                [ for i, (key, t) in List.indexed (List.zip keys found) ->
                      let value =
                          match t with
                          | Some _ -> Expr(pos, Var $"p#{i}")
                          | None ->
                              let value = rest.Head
                              rest <- rest.Tail
                              value
                      match key with
                      | KPos _ -> Elem value
                      | KLab label -> Field(label, value) ]
            let target =
                let f = Expr(pos, Var name)
                if types.IsEmpty || not isGeneric then f
                else
                    for TypeX(at, _) as t in types do
                        for used in Ast.typeNames t do
                            if scope.Contains used then
                                fail "7.1" at $"The type arguments of '@{name}' are used while the program compiles, when nothing is known about '{used}'."
                    Expr(pos, Instantiate(f, types))
            let parameters = [ for i, t in List.indexed found do match t with Some t -> yield Pattern(pos, PAnn(Some $"p#{i}", TypeX(pos, TName(t, [])))) | None -> () ]
            let branch =
                { BPos = pos
                  Pat = Pattern(pos, PSet(List.mapi (fun i p -> KPos i, p) parameters, Others.none))
                  Guard = None
                  Services = []
                  Result = None
                  Body = Expr(pos, Block([], Expr(pos, Call(target, Expr(pos, Node.Set given))))) }
            Expr(pos, Fn([], [ branch ]))
        if early.IsEmpty && (types.IsEmpty || not isGeneric) then
            // The function itself takes the arguments.
            let given = List.choose id found
            let labels = String.concat "\n" labels
            let shape = struct (types.Length, count, labels, String.concat "," given)
            let result, needs =
                match called.Results.TryGetValue shape with
                | true, result -> result
                | _ ->
                    let result = called.Definitions.Check(wrapper ())
                    called.Results[shape] <- result
                    result
            let definitions, target =
                if needs then caller.Provided(name, pos) else called.Definitions, called.Function.Value
            target, I.Runtime.Shape.Get(0, "", count, labels), List.zip given arguments, definitions, result
        else
            let used = early |> List.collect (Ast.free >> List.ofSeq)
            let definitions = if used.IsEmpty then called.Definitions else host.Define (caller.Needed(name :: used, pos)) pos
            let wrapper = wrapper ()
            let result, needs = definitions.Check wrapper
            let given = [ for t, argument in List.zip found arguments do match t with Some t -> yield t, argument | None -> () ]
            let definitions, target =
                if needs then caller.Provide(name :: used, wrapper, pos)
                else definitions, withoutServices (definitions.Value wrapper)
            target, I.Runtime.Shape.Get(0, "", given.Length, ""), given, definitions, result

    /// Makes a call, and gives its result to 'read', with the number of the expansion.
    member private x.Call
        (
            scope: Set<string>,
            pos: Pos,
            region: Written option,
            compile: Compile,
            name: string,
            types: TypeX list,
            items: Item list,
            read: Definitions -> TypeX option -> (obj -> Syntax) -> obj -> 'a
        ) : 'a =
        let owner =
            match x :: imported |> List.tryFind (fun e -> e.Defines name) with
            | Some owner -> owner
            | None -> fail "7.1" pos $"The function '{name}' is not defined at the top level."
        depth <- depth + 1
        if depth > 200 then fail "7.1" pos $"The expansion of '@{name}' does not terminate."
        let unnamed = [ for item in items do match item with Elem e -> yield e | _ -> () ]
        let named =
            [ for item in items do
                  match item with
                  | Field(label, e) -> yield label, e
                  | _ -> () ]
            |> List.sortWith (fun (a, _) (b, _) -> String.CompareOrdinal(a, b))
        let labels = List.map fst named
        if List.distinct labels <> labels then fail "7.1" pos $"An argument of '@{name}' is given twice."
        let arguments = unnamed @ List.map snd named
        let target, shape, given, definitions, resultType = owner.Prepare(x, scope, pos, name, types, labels, arguments)
        let places = Places(HashIdentity.Reference: IEqualityComparer<obj>)
        let values =
            [| for t, argument in given ->
                   match t, argument with
                   | "Int", Value(Expr(_, Lit(LInt n))) -> box n
                   | "Float", Value(Expr(_, Lit(LFloat f))) -> box f
                   | "String", Value(Expr(_, Lit(LStr text))) -> box text
                   | _, Value e -> toValue places (encode (box e) typeof<Expr>)
                   | _, Type(TypeX(at, THole)) -> fail "7.1" at "'_' leaves a type argument of a function to be determined, so it is not a type."
                   | _, Type t -> toValue places (x.Syntax(scope, t)) |]
        let result =
            try
                host.Evaluate(fun () -> target (I.Runtime.SetValue(shape, values)) (compilerFor places pos region compile))
            with
            | :? Outdated -> reraise ()
            | e -> fail "7.1" pos $"'{name}' failed while the program compiled: {e.Message}"
        serial <- serial + 1
        let report at rule message = faults.Report(defaultArg rule (if region.IsSome then "7.4" else "7.1"), at, message)
        let made = read definitions resultType (ofValue places serial >> withoutErrors report pos) result
        depth <- depth - 1
        made

    member private x.Invoke(scope: Set<string>, pos: Pos, name: string, types: TypeX list, items: Item list) : Expr =
        x.Call(scope, pos, None, compilesNothing, name, types, items, fun definitions resultType syntaxOf result ->
            match resultType with
            | None ->
                let expression =
                    try decode pos typeof<Expr> (syntaxOf result) :?> Expr
                    with Malformed -> fail "7.1" pos $"'{name}' returned syntax that is not a valid expression."
                validate pos expression
                map x.Replace scope expression
            | Some t ->
                let constructor id =
                    match definitions.Constructor id with
                    | Some name -> name
                    | None -> fail "7.1" pos $"The result of '@{name}' has a value of a type that only a function knows."
                // The value has the type that the call would have [7.1].
                let name = $"result#{serial}"
                Expr(pos, Block([ Let(pos, Pattern(pos, PAnn(Some name, t)), written pos constructor result) ], Expr(pos, Var name))))

    /// The definitions that a call at the top level gives [7.1], which can be a region. 'compile' reads the languages of .NET
    /// for it.
    member x.Definitions
        (pos: Pos, region: Written option, compile: Compile, name: string, types: TypeX list, items: Item list)
        : Stmt list =
        x.Call(Set.empty, pos, region, compile, name, types, items, fun _ resultType syntaxOf result ->
            if resultType.IsSome then fail "7.1" pos $"'@{name}' has a value, and only definitions can appear at the top level of a file."
            // An error in place of the definitions.
            let rec isBroken s = match s with At(_, inner) -> isBroken inner | Node("Var", name, _) -> name = Broken | _ -> false
            let statements =
                try
                    match syntaxOf result with
                    | found when isBroken found -> []
                    | found -> decode pos typeof<Stmt list> found :?> Stmt list
                with Malformed -> fail "7.1" pos $"'{name}' returned syntax that is not a list of definitions."
            for statement in statements do validateDefinition (Ast.stmtPos statement) statement
            List.map (mapStmt lowerQuotes Set.empty) statements)
