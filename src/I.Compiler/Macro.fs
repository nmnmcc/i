// SPDX-License-Identifier: GPL-3.0-or-later

/// Section 7 of SPEC.md: syntax as values, templates, and macro expansion. Expansion precedes type checking.
module I.Compiler.Macro

// The F# reflection functions represent None as null, so this file cannot satisfy the nullness checker.
#nowarn "3261" "3262" "3264"

open System
open System.Collections.Generic
open System.Globalization
open System.Reflection
open Microsoft.FSharp.Reflection

[<Literal>]
let private Fresh = "#?"

/// A syntax tree in the form that a macro sees, or an expression that a template inserts.
type private Syntax =
    | Node of kind: string * text: string * kids: Syntax list
    | Insert of Expr
    /// Syntax with the place where it is written. A macro does not see the place.
    | At of Pos * Syntax

/// The places of the arguments of a macro, by the identity of the values that the macro receives for them. What the
/// macro puts into its result as it is keeps its place, for the errors in it.
type private Places = Dictionary<obj, Pos>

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
        let (TypeX(at, node)) = value :?> TypeX
        At(at, encode (box node) typeof<TypeNode>)
    elif isList t then
        let element = t.GetGenericArguments()[0]
        Node("List", "", [ for item in (value :?> Collections.IEnumerable) -> encode item element ])
    else
        let layout = layoutOf t
        let case = layout.Cases[layout.Tag value]
        match case.Read value, case.Fields with
        // A case that holds one string, such as Var, keeps it in the text of the node.
        | [| :? string as s |], [ _ ] -> Node(case.Name, s, [])
        | values, types ->
            Node(case.Name, "", [ for v, vt in Seq.zip values types do if vt <> typeof<Pos> then yield encode v vt ])

exception private Malformed

/// 'pos' is the place of syntax that has none of its own.
let rec private decode (pos: Pos) (t: Type) (syntax: Syntax) : obj =
    match syntax with
    | At(at, inner) -> decode at t inner
    | Insert _ -> raise Malformed
    | Node(kind, text, kids) ->
    let expect k = if kind <> k then raise Malformed
    let fields (types: Type list) =
        let wanted = types |> List.filter ((<>) typeof<Pos>)
        if wanted.Length <> kids.Length then raise Malformed
        let mutable rest = kids
        [| for ft in types do
               if ft = typeof<Pos> then yield box pos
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
    elif t = typeof<TypeX> then box (TypeX(pos, decode pos typeof<TypeNode> syntax :?> TypeNode))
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
            | Fn(names, branches) ->
                Fn(names,
                   [ for b in branches ->
                       let scope = Set.union scope (set (Ast.patNames b.Pat @ List.map fst b.Services))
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
            | Macro(n, items) ->
                Macro(n,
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
        at (Call(at (External read), at (Node.Set [ Elem(at (Lit(LStr text))) ])))
    | _ -> invalidArg "value" "The value is not data."

/// What the function of an invocation makes of an argument [7.1].
type Receives =
    /// The parameter has the type '#Syntax'.
    | Itself
    /// The parameter takes the value. The function tells whether it takes every value of 'Int', 'Float', or 'String'.
    | Its of (string -> bool)

/// A call that the compiler has compiled, as a program whose value is a function that makes it.
type Compiled =
    { Program: Assembly
      /// The type of the result, or none if the result is syntax.
      Result: TypeX option
      /// The name of a constructor by its number, if the top level of a module defines it.
      Constructor: int -> string option }

/// Compiles a call of a function that is defined at the top level. The arguments are the definitions that the function needs,
/// the name of the function, the place of the call, and what tells the other definitions and the call, given what the
/// parameters receive.
type Compile = Stmt list -> string -> Pos -> ((Key -> Receives) -> Stmt list * Expr) -> Compiled

/// Expands the templates and the macro invocations of a module. 'imported' has the expanders of all modules on which the
/// module depends, in the order in which these are evaluated.
type Expander(faults: Faults, compile: Compile, imported: Expander list, statements: Stmt list) =
    let statements = statements |> List.map (mapStmt lowerQuotes Set.empty)
    let definitions = Dictionary<string, Stmt>()
    do
        for s in statements do
            match s with
            | Let(_, p, _) -> for n in Ast.patNames p do definitions[n] <- s
            | _ -> ()
    /// What the parameters of a function receive, for each way that its arguments are given: how many by position, and which
    /// by name.
    let receives = Dictionary<struct (string * int * string), Receives list>()
    /// The calls that take their arguments when they run. The last text says which of them are literals of which type.
    let calls = Dictionary<struct (string * int * string * string), I.Runtime.Function * Compiled>()
    let expanded = Dictionary<Stmt, Stmt>(HashIdentity.Reference)
    let expanding = HashSet<Stmt>(HashIdentity.Reference)
    let mutable serial = 0
    let mutable depth = 0

    /// The statements of the module, without templates and macro invocations.
    member x.Statements : Stmt list = List.map x.Statement statements

    member private _.Defines(name: string) = definitions.ContainsKey name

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
        | Macro(Broken, _) -> Some(Expr(p, Var Broken))
        | Macro(name, arguments) ->
            let outer = depth
            let otherwise () =
                depth <- outer
                Expr(p, Var Broken)
            Some(faults.Attempt(otherwise, fun () -> x.Invoke(scope, p, name, arguments)))
        | _ -> None

    /// Returns the definitions that names need, in the order in which they are evaluated, with their macros expanded.
    /// Types are always among them, because they cost little. What needs a definition with an error does not run.
    member private x.Needed(names: string list, pos: Pos) : Stmt list =
        let expanders = imported @ [ x ]
        let needed = HashSet<Stmt>(HashIdentity.Reference)
        let pending = Stack<string>(names)
        while pending.Count > 0 do
            let name = pending.Pop()
            if name = Broken then giveUp pos
            // A value that the macro constructs can be shown [5.8].
            if Ast.isNominal name then pending.Push(Modules.beside name Modules.sourceFunction)
            match expanders |> List.tryFind (fun e -> e.Defines name) with
            | Some owner ->
                match owner.Expanded name with
                | Let(_, _, e) as s when needed.Add s -> for n in Ast.free e do pending.Push n
                | _ -> ()
            | None -> ()
        [ for e in expanders do
              for s in e.Known do
                  match s with
                  | TypeDef _ -> yield s
                  | _ when needed.Contains s -> yield s
                  | _ -> () ]

    /// The definition of a name of the module, expanded.
    member private x.Expanded(name: string) : Stmt = x.Statement definitions[name]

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

    /// Compiles a call of a function of the module. 'caller' has the invocation, whose arguments by name are the last ones, with
    /// their 'labels' in the order in which a set keeps them. Returns the type of each argument that the call takes when it
    /// runs. One without a type is a part of the call.
    member private x.Load
        (caller: Expander, scope: Set<string>, pos: Pos, name: string, labels: string list, arguments: Expr list)
        : string option list * I.Runtime.Function * Compiled =
        let positions = arguments.Length - labels.Length
        let keys = [ for i in 0 .. positions - 1 -> KPos i ] @ [ for label in labels -> KLab label ]
        let labels = String.concat "\n" labels
        let typesOf (receives: Receives list) =
            [ for receives, Expr(_, node) in List.zip receives arguments ->
                  match receives, node with
                  | Itself, _ -> Some "#Syntax"
                  | Its takes, Lit l ->
                      let name = match l with LInt _ -> "Int" | LFloat _ -> "Float" | LStr _ -> "String"
                      if takes name then Some name else None
                  | _ -> None ]
        let variant (types: string option list) =
            struct (name, positions, labels, types |> List.map (Option.defaultValue "") |> String.concat ",")
        let known =
            match receives.TryGetValue(struct (name, positions, labels)) with
            | true, found ->
                let types = typesOf found
                match calls.TryGetValue(variant types) with
                | true, (f, compiled) -> Some(types, f, compiled)
                | _ -> None
            | _ -> None
        match known with
        | Some known -> known
        | None ->
            let needed = x.Needed([ name ], pos)
            let mutable types = []
            // (p0 : #Syntax, p1 : Int) { name(p0, side + 1, label = p1) }, so that the type checker checks the function and
            // its arguments.
            let call (receivesAt: Key -> Receives) =
                let found = List.map receivesAt keys
                receives[struct (name, positions, labels)] <- found
                types <- typesOf found
                let parameters = [ for i, t in List.indexed types do match t with Some t -> yield $"p#{i}", TypeX(pos, TName(t, [])) | None -> () ]
                let early = [ for t, argument in List.zip types arguments -> if t.IsSome then None else Some(caller.Early(name, scope, argument)) ]
                let given =
                    [ for i, (key, early) in List.indexed (List.zip keys early) ->
                          let value = early |> Option.defaultWith (fun () -> Expr(pos, Var $"p#{i}"))
                          match key with
                          | KPos _ -> Elem value
                          | KLab label -> Field(label, value) ]
                let branch =
                    { BPos = pos
                      Pat = Pattern(pos, PSet([ for i, (n, t) in List.indexed parameters -> KPos i, Pattern(pos, PAnn(Some n, t)) ], Others.none))
                      Guard = None
                      Services = []
                      Result = None
                      Body = Expr(pos, Block([], Expr(pos, Call(Expr(pos, Var name), Expr(pos, Node.Set given))))) }
                let used = early |> List.collect (Option.toList >> List.collect (Ast.free >> List.ofSeq))
                (if used.IsEmpty then needed else caller.Needed(name :: used, pos)), Expr(pos, Fn([], [ branch ]))
            let compiled = compile needed name pos call
            let run = nonNull ((nonNull (compiled.Program.GetType "$Program")).GetMethod "Run")
            let f =
                I.Runtime.Scheduler.Complete(fun () -> nonNull (run.Invoke(null, null)) :?> Threading.Tasks.Task<obj>)
                :?> I.Runtime.Function
            if List.forall Option.isSome types then calls[variant types] <- (f, compiled)
            types, f, compiled

    member private x.Invoke(scope: Set<string>, pos: Pos, name: string, items: Item list) : Expr =
        let owner =
            match x :: imported |> List.tryFind (fun e -> e.Defines name) with
            | Some owner -> owner
            | None -> fail "7.1" pos $"The function '{name}' is not defined at the top level."
        depth <- depth + 1
        if depth > 200 then fail "7.1" pos $"The expansion of '@{name}' does not terminate."
        let positions = [ for item in items do
                              match item with
                              | Elem e -> yield e
                              | _ -> () ]
        let named =
            [ for item in items do
                  match item with
                  | Field(label, e) -> yield label, e
                  | _ -> () ]
            |> List.sortWith (fun (a, _) (b, _) -> String.CompareOrdinal(a, b))
        let labels = List.map fst named
        if List.distinct labels <> labels then fail "7.1" pos $"An argument of '@{name}' is given twice."
        let arguments = positions @ List.map snd named
        let types, f, compiled = owner.Load(x, scope, pos, name, labels, arguments)
        let places = Places(HashIdentity.Reference)
        let values =
            [| for t, (Expr(_, node) as argument) in List.zip types arguments do
                   match t, node with
                   | None, _ -> ()
                   | Some "Int", Lit(LInt n) -> yield box n
                   | Some "Float", Lit(LFloat f) -> yield box f
                   | Some "String", Lit(LStr text) -> yield box text
                   | _ -> yield toValue places (encode (box argument) typeof<Expr>) |]
        let result =
            try
                let argument = I.Runtime.SetValue(I.Runtime.Shape.Get(0, "", values.Length, ""), values)
                I.Runtime.Scheduler.Complete(fun () -> f.Invoke(argument, null))
            with e -> fail "7.1" pos $"'{name}' failed while the program compiled: {e.Message}"
        serial <- serial + 1
        let expression =
            match compiled.Result with
            | None ->
                let expression =
                    try decode pos typeof<Expr> (ofValue places serial result) :?> Expr
                    with Malformed -> fail "7.1" pos $"'{name}' returned syntax that is not a valid expression."
                validate pos expression
                map x.Replace scope expression
            | Some t ->
                let constructor id =
                    match compiled.Constructor id with
                    | Some name -> name
                    | None -> fail "7.1" pos $"The result of '@{name}' has a value of a type that only a function knows."
                // The value has the type that the call would have [7.1].
                let name = $"result#{serial}"
                Expr(pos, Block([ Let(pos, Pattern(pos, PAnn(Some name, t)), written pos constructor result) ], Expr(pos, Var name)))
        depth <- depth - 1
        expression
