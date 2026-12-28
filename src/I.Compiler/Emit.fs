// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

/// Generates IL. Types are erased: every i value is an object, and services are passed as one hidden argument.
///
/// A function value is an instance of a class that derives from 'Function'. When every branch of a definition takes
/// the same number of positional arguments, the class also has a method with one parameter for each argument, and a
/// call that names the definition uses that method directly.
///
/// A function can wait if it calls a function value, or a method of a region that returns a task, or a function that
/// can. The emitter finds these functions first. All others are ordinary methods: they cost nothing for waiting.
///
/// The method of a function that can wait is a runtime-async method of .NET, which returns a task, and each such call
/// waits for it. A call that does not have to wait runs like an ordinary call; one that waits holds no thread.
///
/// A chain of calls in tail position does not use up the stack [5.2]. A call of the function that it is in is a jump.
/// A call that names a function that cannot come back to this one is an ordinary call, so no chain of such calls
/// repeats. Any other is made with the 'tail.' prefix by a method that cannot wait. A runtime-async method cannot use
/// it, and returns a 'Pending' call, which the nearest caller that is not in tail position makes.
module I.Compiler.Emit

open System
open System.Collections.Generic
open System.Diagnostics
open System.Diagnostics.SymbolStore
open System.Reflection
open System.Reflection.Emit
open System.Reflection.Metadata
open System.Reflection.Metadata.Ecma335
open System.Reflection.PortableExecutable
open System.Runtime.CompilerServices
open System.Threading.Tasks
open I.Compiler.Check
open I.Runtime

type private Loc =
    | Local of LocalBuilder
    | Argument of int
    /// A field of the closure, which is argument 0.
    | Captured of FieldBuilder
    /// A static field that holds a top-level definition.
    | Global of FieldBuilder

/// What the emitter knows about the value of a name, so that a call needs no function value.
type private Known =
    /// A method of a definition. The method of a closure needs the closure, which is the value of the name. 'source'
    /// is the function that the method is of.
    | Method of arity: int * method': MethodBuilder * closure: TypeBuilder option * parameters: I.Compiler.Parameter list * source: Expr
    /// A method of a region with a 'params' array: the fixed arguments, and then the others as one array.
    | Params of fixedCount: int * method': MethodBuilder * closure: TypeBuilder option * source: Expr
    | Construct of shape: FieldBuilder * arity: int
    /// The predefined functions that are written out where they are called: 'panic', and the array of positions that
    /// the templates of macros are built with.
    | Panics
    | Positions

type private Binding = { Loc: Loc; Known: Known option }

/// How a predefined name gets its value, and what is known about it.
type private Predefinition =
    /// The constructor of a nominal type, by its identifier, name, and number of positions.
    | Constructs of id: int * name: string * positions: int
    | Primitive of Known

/// The method that is being emitted. Its tail calls to itself become jumps.
type private Frame =
    { Method: MethodBuilder
      Start: Label
      /// The index of the first argument.
      First: int }

type private Ctx =
    { IL: ILGenerator
      Globals: Map<string, Binding>
      Locals: Map<string, Binding>
      Services: Loc
      Frame: Frame option
      /// The function whose code is being emitted, and whether its method can wait.
      Function: Expr option
      Async: bool
      /// The methods of the functions that enclose the code, the innermost first.
      Ancestors: MethodBuilder list }

/// A function class whose method bodies are not yet emitted.
type private Shell =
    { Class: TypeBuilder
      Constructor: ConstructorBuilder
      /// The definition name, or None for a function written in place.
      Name: string option
      /// The class holds the values that the function uses from the enclosing functions.
      Captured: (string * FieldBuilder) list
      Static: bool
      /// The method with one parameter for each argument.
      Direct: (int * MethodBuilder) option
      /// The method of a region takes the further arguments of a call as one array, which is its last parameter.
      Variadic: bool
      Invoke: MethodBuilder
      /// The function can wait.
      Waits: bool
      Source: Expr }

/// Reflection lookups. A missing member is a compiler defect, not a program error.
module private Member =
    let private require what (m: 'm | null) : 'm =
        match m with
        | null -> failwith $"The runtime does not contain {what}."
        | m -> m

    let method' (t: Type) (name: string) = require name (t.GetMethod name)
    let getter (t: Type) (name: string) = require name (t.GetMethod $"get_{name}")
    let ctor (t: Type) (parameters: Type[]) = require t.Name (t.GetConstructor parameters)

let private op name = Member.method' typeof<Operations> name

/// The number of the constructor '#Syntax' [7.2].
[<Literal>]
let SyntaxNumber = 3

/// The numbers of the constructors that every program has.
let Numbers = Map [ "#True", 1; "#False", 2; "#Syntax", SyntaxNumber; "#Foreign", 4; "#Compiler", 5; "#Fail", 6 ]

/// The number of a constructor in the shapes of its values. Those of 'wellKnown' are the same in every program.
let numberOf (wellKnown: IReadOnlyDictionary<Def, int>) (d: Def) : int =
    match wellKnown.TryGetValue d with
    | true, number -> number
    | _ -> d.Id + 100

/// What the method of an i function returns. Its body returns the value itself.
let private task = typeof<Task<obj>>

/// The method of 'AsyncHelpers' that waits for a task, or a value task, of a type.
let private awaiter (taskType: Type) : MethodInfo =
    let generic = taskType.IsGenericType
    let definition = if generic then taskType.GetGenericTypeDefinition() else taskType
    let takes (p: Type) =
        if generic then p.IsGenericType && p.GetGenericTypeDefinition() = definition else p = definition
    let waits (m: MethodInfo) =
        m.Name = "Await"
        && match m.GetParameters() with
           | [| parameter |] -> takes parameter.ParameterType
           | _ -> false
    let found = typeof<AsyncHelpers>.GetMethods() |> Array.find waits
    if generic then found.MakeGenericMethod(taskType.GetGenericArguments()) else found

/// What the arrays of i and .NET share [6.2].
let private conversion name = Member.method' typeof<Conversions> name

/// 'AsImmutableArray' or 'AsArray', which see the same elements as the other type, for elements of a type.
let private asShared (name: string) (item: Type) =
    (Member.method' typeof<Runtime.InteropServices.ImmutableCollectionsMarshal> name).MakeGenericMethod item

/// Makes a method a runtime-async method, which can wait without a thread.
let private asynchronous (method': MethodBuilder) =
    method'.SetImplementationFlags(MethodImplAttributes.IL ||| MethodImplAttributes.Async)
    method'

/// The operators are not values, so a call to one becomes a direct call.
let private operators =
    dict [ "+", "Add"; "-", "Subtract"; "*", "Multiply"; "/", "Divide"; "%", "Remainder"; "%neg", "Negate"
           "<", "Less"; "<=", "LessOrEqual"; ">", "Greater"; ">=", "GreaterOrEqual"
           "==", "Equal"; "!=", "NotEqual"; "<>", "Concat" ]

/// The methods of 'Function' that take their arguments separately, by arity.
let private applies = [| "Apply0"; "Apply1"; "Apply2"; "Apply3" |]

let private publicStatic = MethodAttributes.Public ||| MethodAttributes.Static ||| MethodAttributes.HideBySig
let private publicVirtual = MethodAttributes.Public ||| MethodAttributes.Virtual ||| MethodAttributes.HideBySig
let private staticClass = TypeAttributes.Public ||| TypeAttributes.Abstract ||| TypeAttributes.Sealed

/// The positional arguments of a call, if it has only those.
let private positional (items: Item list) =
    if items |> List.forall (function Elem _ -> true | _ -> false) then
        Some [| for item in items do match item with Elem a -> a | _ -> () |]
    else None

/// Where an expression starts. An operator has the position of its sign.
let rec private startOf (e: Expr) : Pos =
    let (Expr(pos, node)) = e
    let first =
        match node with
        | Call(f, Expr(_, Set(Elem a :: _))) -> [ f; a ]
        | Call(e, _)
        | Give(e, _)
        | Get(e, _) -> [ e ]
        | _ -> []
    (pos, List.map startOf first) ||> List.fold (fun earliest other ->
        if other.File = earliest.File && (other.Line, other.Column) < (earliest.Line, earliest.Column) then other else earliest)

/// Emits a program. 'waiting' holds the functions that can wait. Without it, the emitter takes every function for one
/// that can, and finds out which do; the code that it emits then is thrown away.
type private Emitter
    (
        name: string,
        facts: Facts,
        algebra: Algebra,
        wellKnown: IReadOnlyDictionary<Def, int>,
        sources: string option list,
        optimize: bool,
        covered: string option list,
        reached: Set<Pos>,
        waiting: HashSet<Expr> option
    ) =
    /// The functions that call a function value, or a method of a region that returns a task.
    let waiters = HashSet<Expr>(HashIdentity.Reference)
    /// The functions that each function calls by name.
    let callees = Dictionary<Expr, HashSet<Expr>>(HashIdentity.Reference)
    /// Whether a function can wait. The method of a region does so if it returns a task.
    let canWait (source: Expr) =
        match source with
        | Expr(_, External _) ->
            match facts.Externs[source].Result with
            | Interop.MTask _ -> true
            | _ -> false
        | _ ->
            match waiting with
            | Some known -> known.Contains source
            | None -> true
    let called (ctx: Ctx) (target: Expr) =
        ctx.Function
        |> Option.iter (fun caller ->
            match callees.TryGetValue caller with
            | true, targets -> targets.Add target |> ignore
            | _ -> callees[caller] <- HashSet<Expr>([ target ], HashIdentity.Reference))
    let assembly = PersistedAssemblyBuilder(AssemblyName name, typeof<obj>.Assembly)
    let moduleBuilder = assembly.DefineDynamicModule name
    let documents: ISymbolDocumentWriter option[] =
        [| for path in sources -> path |> Option.map (fun p -> moduleBuilder.DefineDocument(p, Guid.Empty)) |]
    let shapesType = moduleBuilder.DefineType("$Shapes", staticClass)
    let testsType = moduleBuilder.DefineType("$Tests", staticClass)
    let globalsType = moduleBuilder.DefineType("$Globals", staticClass)
    let programType = moduleBuilder.DefineType("$Program", staticClass)
    let types = List<TypeBuilder>()
    let shapes = Dictionary<struct (int * string * int * string), FieldBuilder>()
    /// The statements of which the program notes that they have run, by their places, and the field of the notes.
    let noted = Dictionary<Pos, int>()
    let covered = List.toArray covered
    let notes = lazy shapesType.DefineField("Notes", typeof<bool[]>, FieldAttributes.Public ||| FieldAttributes.Static)
    /// How the set patterns that take names or have defaults take a set.
    let plans = Dictionary<struct (FieldBuilder * string * string * int), FieldBuilder>()
    /// A set without elements is immutable, so there is one value of each such shape.
    let empties = Dictionary<FieldBuilder, FieldBuilder>(HashIdentity.Reference)
    let tests = Dictionary<struct (Ty * Ty), MethodBuilder>()
    let mutable classes = 0
    let mutable globals = 0
    let mutable parts = 0
    /// The source of each function that has a method with a parameter for each argument, and the scope of its names.
    let definitions = Dictionary<MethodBuilder, struct (Expr * Ctx)>(HashIdentity.Reference)
    /// Makes the calls that a function left in tail position, until there is a value.
    let forceMethod = asynchronous (programType.DefineMethod("Force", publicStatic, task, [| typeof<obj> |]))
    /// The methods that convert the elements of an array, from one type to another.
    let arrays = Dictionary<struct (Interop.Marshal * Type * Type), MethodBuilder>()
    /// The methods that make the struct of a value, and the value of a struct.
    let toStructs = Dictionary<Type, MethodBuilder>()
    let fromStructs = Dictionary<Type, MethodBuilder>()
    /// The offset of the last sequence point of each method.
    let marked = Dictionary<ILGenerator, int>(HashIdentity.Reference)

    let newClass (kind: string) (parent: Type) =
        classes <- classes + 1
        let t = moduleBuilder.DefineType($"{kind}~{classes}", TypeAttributes.Public ||| TypeAttributes.Sealed, parent)
        types.Add t
        t

    let newGlobal (name: string) =
        globals <- globals + 1
        globalsType.DefineField($"{Modules.display name}~{globals}", typeof<obj>, FieldAttributes.Public ||| FieldAttributes.Static)

    let constructorId (d: Def option) = d |> Option.map (numberOf wellKnown) |> Option.defaultValue 0

    let shape (d: Def option) (keys: Key list) : FieldBuilder =
        let positions = keys |> List.filter (function KPos _ -> true | _ -> false) |> List.length
        let labels = keys |> List.choose (function KLab l -> Some l | _ -> None) |> List.sortWith (fun a b -> String.CompareOrdinal(a, b)) |> String.concat "\n"
        let id = constructorId d
        let shapeName = match d with Some d -> Modules.display d.Name | None -> ""
        let key = struct (id, shapeName, positions, labels)
        match shapes.TryGetValue key with
        | true, f -> f
        | _ ->
            let f = shapesType.DefineField($"S{shapes.Count}", typeof<Shape>, FieldAttributes.Public ||| FieldAttributes.Static)
            shapes[key] <- f
            f

    /// The field that holds how a pattern with these keys takes a set [4.16]. 'optional' are the keys that can be left
    /// out, and 'further' is 1 for '..name' and 2 for '..'.
    let plan (d: Def option) (keys: Key list) (parameters: I.Compiler.Parameter list) (optional: Set<Key>) (further: int) =
        let shapeField = shape d keys
        let ordered = List.sort keys
        let names =
            [ for key in ordered do
                  match key with
                  | KPos _ ->
                      yield
                          parameters
                          |> List.tryPick (fun p -> if p.Key = key then p.Name else None)
                          |> Option.defaultValue ""
                  | KLab _ -> () ]
            |> String.concat "\n"
        let optional = String [| for key in ordered -> if optional.Contains key then '1' else '0' |]
        let id = struct (shapeField, names, optional, further)
        match plans.TryGetValue id with
        | true, f -> f
        | _ ->
            let f = shapesType.DefineField($"P{plans.Count}", typeof<Parameters>, FieldAttributes.Public ||| FieldAttributes.Static)
            plans[id] <- f
            f

    let ldint (il: ILGenerator) (n: int) = il.Emit(OpCodes.Ldc_I4, n)

    let load (ctx: Ctx) (loc: Loc) =
        match loc with
        | Local l -> ctx.IL.Emit(OpCodes.Ldloc, l)
        | Argument i -> ctx.IL.Emit(OpCodes.Ldarg, int16 i)
        | Captured f ->
            ctx.IL.Emit OpCodes.Ldarg_0
            ctx.IL.Emit(OpCodes.Ldfld, f)
        | Global f -> ctx.IL.Emit(OpCodes.Ldsfld, f)

    /// Stores the value on the stack.
    let save (ctx: Ctx) (loc: Loc) =
        match loc with
        | Local l -> ctx.IL.Emit(OpCodes.Stloc, l)
        | Global f -> ctx.IL.Emit(OpCodes.Stsfld, f)
        | Argument _
        | Captured _ -> failwith "A definition is stored in a local or a static field."

    let tryLookup (ctx: Ctx) (n: string) =
        match ctx.Locals.TryFind n with
        | Some b -> Some b
        | None -> ctx.Globals.TryFind n

    let lookup (ctx: Ctx) (n: string) =
        match tryLookup ctx n with
        | Some b -> b
        | None -> failwith $"The name '{n}' has no location."

    /// Stores the value on the stack in a new local.
    let store (ctx: Ctx) (t: Type) =
        let local = ctx.IL.DeclareLocal t
        ctx.IL.Emit(OpCodes.Stloc, local)
        Local local

    /// Records the source position of the next instruction, for stack traces and debuggers. A portable PDB cannot
    /// hold two sequence points at one offset.
    let mark (ctx: Ctx) (pos: Pos) =
        match (if pos.File >= 0 && pos.File < documents.Length then documents[pos.File] else None) with
        | Some document ->
            let il = ctx.IL
            match marked.TryGetValue il with
            | true, offset when offset = il.ILOffset -> ()
            | _ ->
                marked[il] <- il.ILOffset
                // A portable PDB has no columns beyond 65535, which one long line can reach.
                // The end column must be less than 65535.
                let column = min pos.Column 0xFFFD
                il.MarkSequencePoint(document, pos.Line, column, pos.Line, column + 1)
        | None -> ()

    /// Notes that a statement runs, if the report of the tests covers its file [5.7].
    let note (ctx: Ctx) (pos: Pos) =
        if pos.File >= 0 && pos.File < covered.Length && covered[pos.File].IsSome then
            let il = ctx.IL
            if not (noted.ContainsKey pos) then noted[pos] <- noted.Count
            il.Emit(OpCodes.Ldsfld, notes.Value)
            ldint il noted[pos]
            ldint il 1
            il.Emit OpCodes.Stelem_I1

    /// Notes that the value of a block or a branch is computed. A block notes its own statements, and the constants of
    /// '&&' and '||' are not in the source.
    let noteValue (ctx: Ctx) (e: Expr) =
        match e with
        | Expr(_, (Block _ | Call(Expr(_, Var("%True" | "%False")), _))) -> ()
        | _ -> note ctx (startOf e)

    /// Marks the position of a call whose arguments are on the stack. The JIT relates machine code to places where the
    /// stack is empty and to 'nop' instructions, so without one, a call would have the position of its last argument.
    let markCall (ctx: Ctx) (pos: Pos) =
        mark ctx pos
        ctx.IL.Emit OpCodes.Nop

    /// Waits for the task on the stack.
    let await (il: ILGenerator) = il.Emit(OpCodes.Call, awaiter task)

    /// Waits in the method of a context, which has to be one that can.
    let awaitIn (ctx: Ctx) =
        if not ctx.Async then failwith "A function that cannot wait waits."
        await ctx.IL

    /// Makes the value on the stack of the result of a call: if it is a call that the function left, the call is made.
    let force (ctx: Ctx) =
        let il = ctx.IL
        let done' = il.DefineLabel()
        il.Emit OpCodes.Dup
        il.Emit(OpCodes.Isinst, typeof<Pending>)
        il.Emit(OpCodes.Brfalse, done')
        il.Emit(OpCodes.Call, forceMethod)
        awaitIn ctx
        il.MarkLabel done'

    /// Whether a call of 'start' can come back to one of the 'targets', through the functions that they name.
    let reaches (start: MethodBuilder) (targets: MethodBuilder list) : bool =
        let visited = HashSet<MethodBuilder>(HashIdentity.Reference)
        let pending = Stack<MethodBuilder>([ start ])
        let mutable found = false
        while not found && pending.Count > 0 do
            let m = pending.Pop()
            if targets |> List.exists (fun t -> obj.ReferenceEquals(t, m)) then found <- true
            elif visited.Add m then
                match definitions.TryGetValue m with
                | true, struct (source, scope) ->
                    for n in Ast.free source do
                        match tryLookup scope n with
                        | Some { Known = Some(Method(_, next, _, _, _) | Params(_, next, _, _)) } -> pending.Push next
                        | _ -> ()
                | _ -> ()
        found

    /// Whether the function of a method can come to call itself by name, so that it can be a loop.
    let recursive (source: Expr) (scope: Ctx) (method': MethodBuilder) : bool =
        Ast.free source
        |> Seq.exists (fun n ->
            match tryLookup scope n with
            | Some { Known = Some(Method(_, next, _, _, _) | Params(_, next, _, _)) } -> reaches next [ method' ]
            | _ -> false)

    let literal (il: ILGenerator) (l: Lit) =
        match l with
        | LInt n ->
            il.Emit(OpCodes.Ldc_I8, n)
            il.Emit(OpCodes.Call, op "Int")
        | LFloat f ->
            il.Emit(OpCodes.Ldc_R8, f)
            il.Emit(OpCodes.Box, typeof<double>)
        | LStr s -> il.Emit(OpCodes.Ldstr, s)

    let castSet (il: ILGenerator) = il.Emit(OpCodes.Castclass, typeof<SetValue>)
    let fields = Member.getter typeof<SetValue> "Fields"

    let newObjectArray (ctx: Ctx) (length: int) (element: int -> unit) =
        let il = ctx.IL
        ldint il length
        il.Emit(OpCodes.Newarr, typeof<obj>)
        for i in 0 .. length - 1 do
            il.Emit OpCodes.Dup
            ldint il i
            element i
            il.Emit OpCodes.Stelem_Ref

    let newSet (ctx: Ctx) (shapeField: FieldBuilder) (length: int) (element: int -> unit) =
        if length = 0 then
            let field =
                match empties.TryGetValue shapeField with
                | true, f -> f
                | _ ->
                    let f = shapesType.DefineField($"E{empties.Count}", typeof<SetValue>, FieldAttributes.Public ||| FieldAttributes.Static)
                    empties[shapeField] <- f
                    f
            ctx.IL.Emit(OpCodes.Ldsfld, field)
        else
            ctx.IL.Emit(OpCodes.Ldsfld, shapeField)
            newObjectArray ctx length element
            ctx.IL.Emit(OpCodes.Newobj, Member.ctor typeof<SetValue> [| typeof<Shape>; typeof<obj[]> |])

    /// Determines whether the value on the stack is the value of a literal.
    let equals (il: ILGenerator) (l: Lit) =
        let test =
            match l with
            | LInt n ->
                il.Emit(OpCodes.Ldc_I8, n)
                "IsInt"
            | LFloat f ->
                il.Emit(OpCodes.Ldc_R8, f)
                "IsFloat"
            | LStr s ->
                il.Emit(OpCodes.Ldstr, s)
                "IsString"
        il.Emit(OpCodes.Call, op test)

    // ---- run-time type tests [4.8] ----

    /// The members of a type that have one run-time representation. If the keys of one of the plain sets are not all known,
    /// plain sets are one kind.
    let kind (isOpen: bool) (m: Ty) =
        match m with
        | Open _ -> "sets"
        | Con(None, _, _) when isOpen -> "sets"
        | Atom a -> a
        | Constant value -> baseOf value
        | Foreign n -> "foreign " + n
        | ArrayOf _ -> "array"
        | FunctionType _ -> "function"
        | Con(d, keys, _) -> "set " + string (constructorId d) + " " + String.Join(",", keys |> List.map (sprintf "%A"))
        | _ -> "any"

    /// Returns a method that determines whether a value that is known to be in t is also in u.
    let rec test (t: Ty) (u: Ty) : MethodBuilder =
        match tests.TryGetValue(struct (t, u)) with
        | true, m -> m
        | _ ->
            let m = testsType.DefineMethod($"T{tests.Count}", publicStatic, typeof<bool>, [| typeof<obj> |])
            tests[struct (t, u)] <- m
            let il = m.GetILGenerator()
            let answer (value: bool) =
                ldint il (if value then 1 else 0)
                il.Emit OpCodes.Ret
            let members = algebra.Kinds t |> List.filter (algebra.IsEmpty >> not)
            let refined, target = algebra.Members u |> List.filter (algebra.IsEmpty >> not) |> List.partition (function Where _ -> true | _ -> false)
            let target =
                target
                // A .NET type can hold values of other representations, so it is tried first.
                |> List.sortBy (function Foreign _ -> 0 | _ -> 1)
            // Nothing is known about the kind of a value of type 'Any' or 'Data', or of a type parameter that is narrowed to a
            // testable type.
            let unknown =
                members |> List.exists (fun m -> m.IsTop || m.IsData)
                || (algebra.IsTestable u && members |> List.exists (function TVar _ -> true | _ -> false))
            // Such a value is looked for in each representation of u.
            let source =
                if not unknown then members
                else
                    [ for m in target do
                          match m with
                          | ArrayOf _ -> yield ArrayOf Top
                          | Con(None, keys, _) -> yield Con(None, keys, [ for _ in keys -> Top ])
                          | Open _ -> yield Open([], [], Top, Top, [])
                          | Con(Some d, keys, _) -> yield Con(Some d, keys, snd (algebra.Widest d))
                          | Atom _
                          | Foreign _ -> yield m
                          | Constant value -> yield Atom(baseOf value)
                          | _ -> () ]
                    |> List.distinct
            // An intersection is in each of its types, and a difference is not in the others.
            for m in refined do
                match m with
                | Where(inside, outside) ->
                    let otherwise = il.DefineLabel()
                    let isIn (u: Ty) (otherwise: OpCode * Label) =
                        il.Emit OpCodes.Ldarg_0
                        il.Emit(OpCodes.Call, test t u)
                        il.Emit(fst otherwise, snd otherwise)
                    for u in inside do isIn u (OpCodes.Brfalse, otherwise)
                    for u in outside do isIn u (OpCodes.Brtrue, otherwise)
                    answer true
                    il.MarkLabel otherwise
                | _ -> ()
            // Whether a value is data shows in all of its parts.
            let isData () =
                if target |> List.contains Data then
                    let otherwise = il.DefineLabel()
                    il.Emit OpCodes.Ldarg_0
                    il.Emit(OpCodes.Call, op "IsData")
                    il.Emit(OpCodes.Brfalse, otherwise)
                    answer true
                    il.MarkLabel otherwise
            if unknown then isData ()
            // Where u is not testable, the checker requires that a value of a type parameter belongs to it.
            if unknown && target |> List.contains Top then answer true
            elif source |> List.exists (function TVar _ -> true | _ -> false) then answer true
            else
                let isOpen = source @ target |> List.exists _.IsOpen
                for group in source |> List.groupBy (kind isOpen) |> List.map snd do
                    let areSets = kind isOpen group.Head = "sets"
                    // Emits a test that the value is a plain set with these keys, and others only where the type allows them.
                    let isSet (keys: Key list) (morePositions: bool) (moreLabels: bool) =
                        ldint il (positionCount keys)
                        il.Emit(OpCodes.Ldstr, String.Join("\n", labelsOf keys))
                        ldint il (if morePositions then 1 else 0)
                        ldint il (if moreLabels then 1 else 0)
                        il.Emit(OpCodes.Call, op "IsSet")
                    let next = il.DefineLabel()
                    let all = group |> List.forall (fun g -> algebra.Fits(g, u))
                    let none = not (group |> List.exists (fun g -> algebra.Meets(g, u)))
                    il.Emit OpCodes.Ldarg_0
                    let isinst (clr: Type) =
                        il.Emit(OpCodes.Isinst, clr)
                        il.Emit(OpCodes.Brfalse, next)
                    match group.Head with
                    | _ when areSets ->
                        isSet [] true true
                        il.Emit(OpCodes.Brfalse, next)
                    | Atom "Int"
                    | Constant(LInt _) -> isinst typeof<int64>
                    | Atom "Float"
                    | Constant(LFloat _) -> isinst typeof<double>
                    | Atom _
                    | Constant(LStr _) -> isinst typeof<string>
                    | ArrayOf _ -> isinst typeof<obj[]>
                    | FunctionType _ -> isinst typeof<Function>
                    | Foreign n -> isinst (Interop.findType n).Value
                    | Con(d, keys, _) ->
                        il.Emit(OpCodes.Isinst, typeof<SetValue>)
                        il.Emit(OpCodes.Brfalse, next)
                        il.Emit OpCodes.Ldarg_0
                        castSet il
                        il.Emit(OpCodes.Callvirt, Member.getter typeof<SetValue> "Shape")
                        il.Emit(OpCodes.Ldsfld, shape d keys)
                        il.Emit(OpCodes.Bne_Un, next)
                    | Open _ | Top | Data | TVar _ | App _ | Union _ | Where _ | Row _ -> failwith "Unexpected member."
                    // A base type or a literal type is in u if u holds its base type or a .NET type that holds it, or
                    // if the value is one of the literals of u.
                    let scalar =
                        match group.Head with
                        | Atom name -> Some name
                        | Constant value -> Some(baseOf value)
                        | _ -> None
                    if all then answer true
                    elif none then answer false
                    elif
                        scalar.IsSome
                        && not (target |> List.exists (function Foreign n -> Interop.holds n (Atom scalar.Value) | _ -> false))
                    then
                        for member' in target do
                            match member' with
                            | Constant value when baseOf value = scalar.Value ->
                                let otherwise = il.DefineLabel()
                                il.Emit OpCodes.Ldarg_0
                                equals il value
                                il.Emit(OpCodes.Brfalse, otherwise)
                                answer true
                                il.MarkLabel otherwise
                            | _ -> ()
                        answer false
                    elif areSets then
                        if not unknown then isData ()
                        // The value is in u if it is in one of the plain set types.
                        for member' in target do
                            match member' with
                            | Con(None, keys, parts)
                            // What a program writes gives no label a type of its own that a set can lack.
                            | Open(keys, parts, _, _, []) ->
                                let otherwise = il.DefineLabel()
                                let positions, labels = furtherAt (KPos 0) member', furtherAt (KLab "") member'
                                il.Emit OpCodes.Ldarg_0
                                isSet keys (positions <> never) (labels <> never)
                                il.Emit(OpCodes.Brfalse, otherwise)
                                for k, part in List.zip keys parts do
                                    il.Emit OpCodes.Ldarg_0
                                    match k with
                                    | KPos p ->
                                        ldint il p
                                        il.Emit(OpCodes.Call, op "Position")
                                    | KLab l ->
                                        il.Emit(OpCodes.Ldstr, l)
                                        il.Emit(OpCodes.Call, op "Label")
                                    il.Emit(OpCodes.Call, test (algebra.UnionOf [ for g in group -> typeAt k g ]) part)
                                    il.Emit(OpCodes.Brfalse, otherwise)
                                let areAll (given: Ty) (wanted: Ty) (others: unit -> unit) =
                                    if wanted <> never && not (algebra.Fits(given, wanted)) then
                                        il.Emit OpCodes.Ldarg_0
                                        others ()
                                        il.Emit OpCodes.Ldnull
                                        il.Emit(OpCodes.Ldftn, test given wanted)
                                        il.Emit(OpCodes.Newobj, Member.ctor typeof<Func<obj, bool>> [| typeof<obj>; typeof<nativeint> |])
                                        il.Emit(OpCodes.Call, op "All")
                                        il.Emit(OpCodes.Brfalse, otherwise)
                                let first = positionCount keys
                                areAll (algebra.UnionOf(group |> List.collect (positionsFrom first))) positions (fun () ->
                                    ldint il first
                                    il.Emit(OpCodes.Call, op "Rest"))
                                let own = labelsOf keys
                                let given = [ for g in group do let certain, optional, further = labelsBeside own g in yield! List.map snd (certain @ optional); yield further ]
                                areAll (algebra.UnionOf given) labels (fun () ->
                                    il.Emit(OpCodes.Ldstr, String.Join("\n", own))
                                    il.Emit(OpCodes.Call, op "Labels"))
                                answer true
                                il.MarkLabel otherwise
                            | Open _ -> failwith "Unexpected member."
                            | _ -> ()
                        answer false
                    else
                        if not unknown then isData ()
                        match group.Head with
                        | Con(d, keys, _) ->
                            let rows =
                                target |> List.choose (function
                                    | Con(e, l, parts) when e = d && l = keys -> Some parts
                                    | _ -> None)
                            let column i =
                                group
                                |> List.map (function Con(_, _, parts) -> parts[i] | _ -> never)
                                |> algebra.UnionOf
                            for row in rows do
                                let otherwise = il.DefineLabel()
                                for i, k in List.indexed keys do
                                    il.Emit OpCodes.Ldarg_0
                                    match k with
                                    | KPos p ->
                                        ldint il p
                                        il.Emit(OpCodes.Call, op "Position")
                                    | KLab l ->
                                        il.Emit(OpCodes.Ldstr, l)
                                        il.Emit(OpCodes.Call, op "Label")
                                    il.Emit(OpCodes.Call, test (column i) row[i])
                                    il.Emit(OpCodes.Brfalse, otherwise)
                                answer true
                                il.MarkLabel otherwise
                            answer false
                        | ArrayOf _ ->
                            // Arrays are told apart by their elements.
                            let elements = algebra.UnionOf [ for g in group do match g with ArrayOf e -> yield e | _ -> () ]
                            for member' in target do
                                match member' with
                                | ArrayOf element ->
                                    let otherwise = il.DefineLabel()
                                    il.Emit OpCodes.Ldarg_0
                                    il.Emit OpCodes.Ldnull
                                    il.Emit(OpCodes.Ldftn, test elements element)
                                    il.Emit(OpCodes.Newobj, Member.ctor typeof<Func<obj, bool>> [| typeof<obj>; typeof<nativeint> |])
                                    il.Emit(OpCodes.Call, op "AllElements")
                                    il.Emit(OpCodes.Brfalse, otherwise)
                                    answer true
                                    il.MarkLabel otherwise
                                | _ -> ()
                            answer false
                        | _ -> answer true
                    il.MarkLabel next
                answer false
            m

    // ---- patterns ----

    /// Jumps to fail if the value does not match. Returns the context with the bound names. A default is added to
    /// 'defaults' with the place of its value and the names that are bound before it.
    let rec matchPattern (ctx: Ctx) (p: Pat) (value: Loc) (fail: Label) (defaults: List<Loc * Expr * Ctx>) : Ctx =
        let il = ctx.IL
        let bind (n: string) =
            match value with
            | Local l when not (n.StartsWith '%') -> l.SetLocalSymInfo(Modules.display n)
            | _ -> ()
            { ctx with Locals = ctx.Locals.Add(n, { Loc = value; Known = None }) }
        match p.Shape with
        | Name n -> bind n
        | Wildcard -> ctx
        | Literal l ->
            load ctx value
            equals il l
            il.Emit(OpCodes.Brfalse, fail)
            ctx
        | Annotated(n, u) ->
            match facts.Domains.TryGetValue p.Source with
            | true, domain ->
                let t = algebra.UnionOf(List.ofSeq domain)
                if not (algebra.Fits(t, u)) then
                    load ctx value
                    il.Emit(OpCodes.Call, test t u)
                    il.Emit(OpCodes.Brfalse, fail)
            | _ -> ()
            match n with
            | Some n -> bind n
            | None -> ctx
        | Fields(d, subs, others) ->
            let keys = List.map fst subs
            // Whether the set can have other keys, which '..' ignores, and '..name' and '.. = name' bind.
            let isOpen = not (Others.isNone others)
            // A set that does not have the keys of the pattern can still give them by name, or leave them to defaults.
            let taken =
                if p.Parameters.IsEmpty && not isOpen then None
                else
                    let optional = set [ for q in p.Parameters do if q.Optional then q.Key ]
                    let further = (if others.Positions.IsSome then 1 else 0) ||| (if others.Labels.IsSome then 2 else 0) ||| (if others.Any then 4 else 0)
                    Some(plan d keys p.Parameters optional further)
            let ask (value: Loc) (question: string) =
                il.Emit(OpCodes.Ldsfld, Option.get taken)
                load ctx value
                il.Emit(OpCodes.Callvirt, Member.method' typeof<Parameters> question)
            let ordered = List.sort keys
            // Leaves the value of a key on the stack.
            let elementOf: Key -> unit =
                if isOpen then
                    // The shape of the set says where the values are.
                    let places = il.DeclareLocal typeof<int[]>
                    ask value "Places"
                    il.Emit(OpCodes.Stloc, places)
                    il.Emit(OpCodes.Ldloc, places)
                    il.Emit(OpCodes.Brfalse, fail)
                    fun key ->
                        load ctx value
                        il.Emit(OpCodes.Ldloc, places)
                        ldint il (List.findIndex ((=) key) ordered)
                        il.Emit(OpCodes.Call, op "Taken")
                else
                    let set = il.DeclareLocal typeof<SetValue>
                    let arranged = il.DefineLabel()
                    load ctx value
                    il.Emit(OpCodes.Isinst, typeof<SetValue>)
                    il.Emit(OpCodes.Stloc, set)
                    il.Emit(OpCodes.Ldloc, set)
                    il.Emit(OpCodes.Brfalse, fail)
                    il.Emit(OpCodes.Ldloc, set)
                    il.Emit(OpCodes.Callvirt, Member.getter typeof<SetValue> "Shape")
                    il.Emit(OpCodes.Ldsfld, shape d keys)
                    match taken with
                    | None -> il.Emit(OpCodes.Bne_Un, fail)
                    | Some _ ->
                        il.Emit(OpCodes.Beq, arranged)
                        ask value "Arrange"
                        il.Emit(OpCodes.Isinst, typeof<SetValue>)
                        il.Emit(OpCodes.Stloc, set)
                        il.Emit(OpCodes.Ldloc, set)
                        il.Emit(OpCodes.Brfalse, fail)
                        il.MarkLabel arranged
                    fun key ->
                        il.Emit(OpCodes.Ldloc, set)
                        il.Emit(OpCodes.Callvirt, fields)
                        ldint il (List.findIndex ((=) key) ordered)
                        il.Emit OpCodes.Ldelem_Ref
            let element (ctx: Ctx) (k: Key) =
                elementOf k
                store ctx typeof<obj>
            let ctx =
                subs |> List.fold (fun ctx (k, q) ->
                    match q.Default, q.Shape with
                    | None, Wildcard -> ctx
                    | None, _ -> matchPattern ctx q (element ctx k) fail defaults
                    | Some value, _ -> matchDefaulted ctx q (element ctx k) value fail defaults) ctx
            let collect (ctx: Ctx) (question: string, collected: Pat) =
                ask value question
                let elements = store ctx typeof<obj>
                let bind (n: string) = { ctx with Locals = ctx.Locals.Add(n, { Loc = elements; Known = None }) }
                match collected.Shape with
                | Name n -> bind n
                | Annotated(n, u) ->
                    // Each element is tested, unless all values that reach the pattern have the type.
                    let reaching = algebra.UnionOf(List.ofSeq facts.Domains[collected.Source])
                    if not (algebra.Fits(reaching, u)) then
                        load ctx elements
                        il.Emit OpCodes.Ldnull
                        il.Emit(OpCodes.Ldftn, test reaching u)
                        il.Emit(OpCodes.Newobj, Member.ctor typeof<Func<obj, bool>> [| typeof<obj>; typeof<nativeint> |])
                        il.Emit(OpCodes.Call, op "All")
                        il.Emit(OpCodes.Brfalse, fail)
                    match n with
                    | Some n -> bind n
                    | None -> ctx
                | _ -> failwith "The pattern of the other keys is not a name."
            [ for q in Option.toList others.Positions do "Rest", q
              for q in Option.toList others.Labels do "Labels", q ]
            |> List.filter (fun (_, q) -> not q.Shape.IsWildcard)
            |> List.fold collect ctx

    /// Matches a name that has a default. The value is null if the set does not have the key.
    and matchDefaulted (ctx: Ctx) (p: Pat) (value: Loc) (fallback: Expr) (fail: Label) (defaults: List<Loc * Expr * Ctx>) =
        let il = ctx.IL
        let absent = il.DefineLabel()
        load ctx value
        il.Emit(OpCodes.Brfalse, absent)
        let bound = matchPattern ctx p value fail defaults
        il.MarkLabel absent
        defaults.Add((value, fallback, ctx))
        bound

    let throwNoMatch (il: ILGenerator) =
        il.Emit(OpCodes.Call, op "NoMatch")
        il.Emit OpCodes.Throw

    /// The number of arguments, if every branch takes that many positional arguments.
    let arityOf (branches: Branch list) : int option =
        let one (branch: Branch) =
            match facts.Patterns[branch.Pat].Shape with
            | Fields(None, subs, others) when Others.isNone others && subs |> List.forall (fun (k, _) -> match k with KPos _ -> true | _ -> false) ->
                Some subs.Length
            | _ -> None
        match branches |> List.map one |> List.distinct with
        | [ n ] -> n
        | _ -> None

    /// A function definition, or the method of a region, which is a function too.
    let isDefinition statement =
        match statement with
        | Let(_, Pattern(_, (PName _ | PAnn(Some _, _))), Expr(_, (Fn _ | External _))) -> true
        | _ -> false

    let definedName statement =
        match statement with
        | Let(_, pattern, _) -> List.head (Ast.patNames pattern)
        | _ -> failwith "The statement is not a definition."

    /// The names of the positions of a function, and the positions that have defaults [4.16].
    let parametersOf (source: Expr) (arity: int) : I.Compiler.Parameter list =
        match source with
        | Expr(_, Fn(_, branches)) -> [ for branch in branches do yield! facts.Patterns[branch.Pat].Parameters ]
        | Expr(_, External _) ->
            // The method of a region names its parameters. A 'params' array takes the further positions.
            let m = facts.Externs[source]
            let declared = m.Method.GetParameters()
            [ for i in 0 .. (if m.Variadic then arity - 1 else arity) - 1 ->
                  { Key = KPos i
                    Name = Some(Names.fromDotNet (nonNull declared[i].Name))
                    Optional = false } ]
        | _ -> []

    let known (shell: Shell) =
        shell.Direct
        |> Option.map (fun (arity, method') ->
            let closure = if shell.Static then None else Some shell.Class
            if shell.Variadic then Params(arity - 1, method', closure, shell.Source)
            else Method(arity, method', closure, parametersOf shell.Source arity, shell.Source))

    /// The position that each item of a call takes in a function with these parameters, or None if the call does not
    /// show it.
    let placement (parameters: I.Compiler.Parameter list) (arity: int) (items: Item list) : int list option =
        if parameters.IsEmpty || items |> List.exists (function Spread _ -> true | _ -> false) then None
        else
            let keys, _ =
                items
                |> List.mapFold (fun position item ->
                    match item with
                    | Field(label, _) -> KLab label, position
                    | _ -> KPos position, position + 1) 0
            let wanted = [ for i in 0 .. arity - 1 -> KPos i ]
            arrange parameters wanted Others.none (List.sort keys)
            |> Option.map (fun placed ->
                let targets = Map.ofList placed
                [ for key in keys ->
                      match targets[key] with
                      | Some(KPos i) -> i
                      | _ -> failwith "A function without a rest takes each argument at a position." ])

    // ---- expressions ----

    /// Leaves the value on the stack, or returns it if the expression is in tail position.
    member private x.Emit(ctx: Ctx, tail: bool, e: Expr) : unit =
        let il = ctx.IL
        let finish () = if tail then il.Emit OpCodes.Ret
        let value inner = x.Emit(ctx, false, inner)
        let (Expr(pos, node)) = e
        match node with
        | Lit l ->
            literal il l
            finish ()
        | Var n ->
            load ctx (lookup ctx n).Loc
            finish ()
        // Type arguments exist only for the checker.
        | Instantiate(target, _) -> x.Emit(ctx, tail, target)
        | Set items ->
            x.EmitSet(ctx, None, items)
            finish ()
        | Get(target, key) ->
            value target
            match key with
            | KPos i ->
                ldint il i
                il.Emit(OpCodes.Call, op "Position")
            | KLab l ->
                il.Emit(OpCodes.Ldstr, l)
                il.Emit(OpCodes.Call, op "Label")
            finish ()
        | Give(body, services) ->
            load ctx ctx.Services
            match services with
            // The services that are written one by one need no set.
            | Expr(_, Set items) when items |> List.forall (function Elem _ -> true | _ -> false) ->
                for item in items do
                    match item with
                    | Elem service ->
                        value service
                        il.Emit(OpCodes.Call, Member.method' typeof<Services> "Add")
                    | _ -> failwith "Not an element."
            | _ ->
                value services
                castSet il
                il.Emit(OpCodes.Call, Member.method' typeof<Services> "Provide")
            let provided = store ctx typeof<Services>
            x.Emit({ ctx with Services = provided }, tail, body)
        | Block(statements, last) ->
            let inner = x.EmitLocals(ctx, statements)
            mark inner (Ast.exprPos last)
            noteValue inner last
            x.Emit(inner, tail, last)
        | Fn _ ->
            let shell = x.Declare(ctx, None, false, e)
            x.Define(ctx, shell)
            x.Instantiate(ctx, shell)
            for n, field in shell.Captured do
                il.Emit OpCodes.Dup
                load ctx (lookup ctx n).Loc
                il.Emit(OpCodes.Stfld, field)
            finish ()
        | Call(Expr(_, Var o), Expr(_, Set items)) when operators.ContainsKey o ->
            for item in items do
                match item with
                | Elem a -> value a
                | _ -> failwith "An operator takes positional arguments."
            markCall ctx pos
            il.Emit(OpCodes.Call, op operators[o])
            finish ()
        | Call(Expr(_, Fn([], branches)), argument) -> x.EmitMatch(ctx, tail, branches, argument)
        | Call(f, argument) -> x.EmitCall(ctx, tail, pos, f, argument)
        | External _ ->
            let shell = x.Declare(ctx, None, false, e)
            x.Define(ctx, shell)
            x.Instantiate(ctx, shell)
            finish ()
        | Bind(method', functions, _) ->
            for function', marshal in List.zip functions facts.Binds[e] do
                value function'
                x.ToClr(il, marshal, None)
            il.Emit(OpCodes.Call, method')
            il.Emit(OpCodes.Call, Member.getter typeof<Operations> "Unit")
            finish ()
        | Quote _
        | Unquote _
        | Macro _ -> failwith "Macros are expanded before code generation."

    member private x.EmitCall(ctx: Ctx, tail: bool, pos: Pos, f: Expr, argument: Expr) =
        let il = ctx.IL
        let value inner = x.Emit(ctx, false, inner)
        let items =
            match argument with
            | Expr(_, Set items) -> items
            | _ -> failwith "A call argument is not a set."
        let arguments = positional items
        let rec target' (f: Expr) =
            match f with
            | Expr(_, Var n) -> tryLookup ctx n
            | Expr(_, Instantiate(f, _)) -> target' f
            | _ -> None
        let target = target' f
        let finish () = if tail then il.Emit OpCodes.Ret
        /// Calls a method that gives a task, and waits for it.
        let call (opcode: OpCode) (method': MethodInfo) =
            markCall ctx pos
            il.Emit(opcode, method')
            awaitIn ctx
            if not tail then force ctx
            // A place where the JIT can relate the return address to the statement of the call, for stack traces.
            il.Emit OpCodes.Nop
            finish ()
        /// Calls the method of a function that cannot wait. It gives the value, and never leaves a call to its caller.
        /// A tail call that can come back is made in place of the frame of a method that cannot wait either; others
        /// keep the frame, so that an error names the places that led to it.
        let run (method': MethodBuilder) =
            markCall ctx pos
            if tail && not ctx.Async && reaches method' ctx.Ancestors then
                il.Emit OpCodes.Tailcall
                il.Emit(OpCodes.Call, method')
            else
                il.Emit(OpCodes.Call, method')
                // As above, for stack traces.
                il.Emit OpCodes.Nop
            finish ()
        /// Returns a call, which is in tail position, for the caller to make.
        let leave (factory: string) =
            mark ctx pos
            il.Emit(OpCodes.Call, Member.method' typeof<Pending> factory)
            il.Emit OpCodes.Ret
        /// Calls the method that takes the arguments separately. 'argument' loads one of them.
        let direct (binding: Binding) (arity: int) (method': MethodBuilder) (closure: TypeBuilder option) (source: Expr) (argument: int -> unit) =
            let push () = for i in 0 .. arity - 1 do argument i
            let receiver () =
                closure |> Option.iter (fun t ->
                    load ctx binding.Loc
                    il.Emit(OpCodes.Castclass, t))
            called ctx source
            match ctx.Frame with
            // A tail call of a function to itself assigns the parameters and jumps, so it is a loop.
            | Some frame when tail && obj.ReferenceEquals(frame.Method, method') ->
                push ()
                load ctx ctx.Services
                for i in arity .. -1 .. 0 do il.Emit(OpCodes.Starg, int16 (frame.First + i))
                il.Emit(OpCodes.Br, frame.Start)
            | _ when not (canWait source) ->
                receiver ()
                push ()
                load ctx ctx.Services
                run method'
            // A tail call that can come back to this function is left to the caller.
            | _ when tail && reaches method' ctx.Ancestors ->
                load ctx binding.Loc
                il.Emit(OpCodes.Castclass, typeof<Function>)
                if arity < applies.Length then
                    push ()
                    load ctx ctx.Services
                    leave $"Of{arity}"
                else
                    newSet ctx (shape None [ for i in 0 .. arity - 1 -> KPos i ]) arity argument
                    load ctx ctx.Services
                    leave "OfSet"
            | _ ->
                receiver ()
                push ()
                load ctx ctx.Services
                call OpCodes.Call method'
        let placed =
            match target, arguments with
            | Some { Known = Some(Method(arity, _, _, _, _)) }, Some arguments when arguments.Length = arity -> None
            | Some { Known = Some(Method(arity, _, _, parameters, _)) }, _ -> placement parameters arity items
            | _ -> None
        match target, arguments with
        | Some({ Known = Some(Method(arity, method', closure, _, source)) } as binding), Some arguments when arguments.Length = arity ->
            direct binding arity method' closure source (fun i -> value arguments[i])
        | Some({ Known = Some(Method(arity, method', closure, _, source)) } as binding), _ when placed.IsSome ->
            // The arguments are computed in the order in which they are written. A position without one is null, and
            // the function computes its default.
            let slots: Loc option[] = Array.create arity None
            for position, item in List.zip placed.Value items do
                match item with
                | Elem a
                | Field(_, a) ->
                    value a
                    slots[position] <- Some(store ctx typeof<obj>)
                | Spread _ -> failwith "A call with a spread value is made through its set."
            direct binding arity method' closure source (fun i ->
                match slots[i] with
                | Some slot -> load ctx slot
                | None -> il.Emit OpCodes.Ldnull)
        | Some({ Known = Some(Params(fixedCount, method', closure, source)) } as binding), Some arguments when arguments.Length >= fixedCount ->
            called ctx source
            closure |> Option.iter (fun t ->
                load ctx binding.Loc
                il.Emit(OpCodes.Castclass, t))
            Array.iter value (Array.truncate fixedCount arguments)
            newObjectArray ctx (arguments.Length - fixedCount) (fun i -> value arguments[fixedCount + i])
            load ctx ctx.Services
            if canWait source then call OpCodes.Call method' else run method'
        | Some { Known = Some(Construct(shapeField, arity)) }, _ when x.HasKeys(items, arity) ->
            x.EmitSet(ctx, Some shapeField, items)
            finish ()
        | Some { Known = Some Panics }, Some [| message |] ->
            value message
            il.Emit(OpCodes.Castclass, typeof<string>)
            markCall ctx pos
            il.Emit(OpCodes.Call, Member.method' typeof<Operations> "Panic")
            finish ()
        | Some { Known = Some Positions }, Some elements ->
            newObjectArray ctx elements.Length (fun i -> value elements[i])
            finish ()
        | _ ->
            // The function that a value holds is not known: it can wait, and a call of it in tail position is left to
            // the caller.
            ctx.Function |> Option.iter (waiters.Add >> ignore)
            value f
            il.Emit(OpCodes.Castclass, typeof<Function>)
            match arguments with
            | Some arguments when arguments.Length < applies.Length ->
                Array.iter value arguments
                load ctx ctx.Services
                if tail then leave $"Of{arguments.Length}"
                else call OpCodes.Callvirt (Member.method' typeof<Function> applies[arguments.Length])
            | _ ->
                value argument
                castSet il
                load ctx ctx.Services
                if tail then leave "OfSet"
                else call OpCodes.Callvirt (Member.method' typeof<Function> "Invoke")

    /// Whether a set has as many keys as a constructor takes, as far as is known before the program runs.
    member private x.HasKeys(items: Item list, arity: int) : bool =
        if items |> List.exists (function Spread _ -> true | _ -> false) then
            x.Layout items |> Option.exists (fun layout -> layout.Length = arity)
        else items.Length = arity

    /// Where each key of a set with spread values comes from, in the order of the fields: the item, and the index in its
    /// fields if it is spread. None if the keys of a spread value are not known.
    member private _.Layout(items: Item list) : (Key * int * int option) list option =
        let positions = Collections.Generic.List<int * int option>()
        let labels = Collections.Generic.SortedDictionary<string, int * int option>(StringComparer.Ordinal)
        let mutable known = true
        items
        |> List.iteri (fun i item ->
            match item with
            | Elem _ -> positions.Add((i, None))
            | Field(label, _) -> labels[label] <- (i, None)
            | Spread inner ->
                match facts.Spreads.TryGetValue inner with
                | true, Some keys ->
                    keys
                    |> List.iteri (fun at key ->
                        match key with
                        | KPos _ -> positions.Add((i, Some at))
                        | KLab label -> labels[label] <- (i, Some at))
                | _ -> known <- false)
        if not known then None
        else
            Some
                [ for position, (item, at) in Seq.indexed positions do
                      yield KPos position, item, at
                  for pair in labels do
                      let item, at = pair.Value
                      yield KLab pair.Key, item, at ]

    /// Creates a set. A constructor gives its own shape.
    member private x.EmitSet(ctx: Ctx, constructor: FieldBuilder option, items: Item list) =
        let il = ctx.IL
        let value inner = x.Emit(ctx, false, inner)
        let shapeOr (keys: unit -> Key list) = match constructor with Some s -> s | None -> shape None (keys ())
        if items.IsEmpty && constructor.IsNone then il.Emit(OpCodes.Call, Member.getter typeof<Operations> "Unit")
        elif items |> List.exists (function Spread _ -> true | _ -> false) && (x.Layout items).IsSome then
            let layout = Array.ofList (x.Layout items).Value
            // Evaluate in source order. Of a spread value, keep the fields.
            let values =
                [| for item in items ->
                       match item with
                       | Elem a
                       | Field(_, a) ->
                           value a
                           store ctx typeof<obj>
                       | Spread a ->
                           value a
                           castSet il
                           il.Emit(OpCodes.Callvirt, fields)
                           store ctx typeof<obj[]> |]
            let shape = shapeOr (fun () -> [ for key, _, _ in layout -> key ])
            newSet ctx shape layout.Length (fun i ->
                let _, item, field = layout[i]
                load ctx values[item]
                field
                |> Option.iter (fun at ->
                    ldint il at
                    il.Emit OpCodes.Ldelem_Ref))
        elif items |> List.exists (function Spread _ -> true | _ -> false) then
            il.Emit(OpCodes.Newobj, Member.ctor typeof<SetBuilder> [||])
            let builder = store ctx typeof<SetBuilder>
            for item in items do
                load ctx builder
                let add name = il.Emit(OpCodes.Callvirt, Member.method' typeof<SetBuilder> name)
                match item with
                | Elem a ->
                    value a
                    add "Add"
                | Field(l, a) ->
                    il.Emit(OpCodes.Ldstr, l)
                    value a
                    add "AddLabel"
                | Spread a ->
                    value a
                    add "Spread"
            load ctx builder
            il.Emit(OpCodes.Callvirt, Member.method' typeof<SetBuilder> "Build")
        elif items |> List.forall (function Elem _ -> true | _ -> false) then
            let elements = items |> List.map (function Elem a -> a | _ -> failwith "Not an element.") |> Array.ofList
            newSet ctx (shapeOr (fun () -> [ for i in 0 .. elements.Length - 1 -> KPos i ])) elements.Length (fun i -> value elements[i])
        else
            // Evaluate in source order. Store the positions in order, and then the labels in ordinal order.
            let values =
                [ for item in items do
                      match item with
                      | Elem a ->
                          value a
                          yield None, store ctx typeof<obj>
                      | Field(l, a) ->
                          value a
                          yield Some l, store ctx typeof<obj>
                      | Spread _ -> failwith "A set with a spread value is built at run time." ]
            let positions = [ for label, at in values do if label.IsNone then yield at ]
            let labels =
                values
                |> List.choose (fun (label, at) -> label |> Option.map (fun l -> l, at))
                |> List.sortWith (fun (a, _) (b, _) -> String.CompareOrdinal(a, b))
            let stored = Array.ofList (positions @ List.map snd labels)
            let keys () = [ for i in 0 .. positions.Length - 1 -> KPos i ] @ [ for l, _ in labels -> KLab l ]
            newSet ctx (shapeOr keys) stored.Length (fun i -> load ctx stored[i])

    /// Computes the defaults of the keys that the set did not have.
    member private x.EmitDefaults(defaults: seq<Loc * Expr * Ctx>) =
        for value, fallback, before in defaults do
            let il = before.IL
            let present = il.DefineLabel()
            load before value
            il.Emit(OpCodes.Brtrue, present)
            x.Emit(before, false, fallback)
            save before value
            il.MarkLabel present

    /// Tries each branch in order. 'start' matches the pattern of a branch and returns its context.
    member private x.EmitBranches
        (ctx: Ctx, tail: bool, branches: Branch list, start: Pat -> Label -> List<Loc * Expr * Ctx> -> Ctx)
        =
        let il = ctx.IL
        let finished = il.DefineLabel()
        for branch in branches do
            let next = il.DefineLabel()
            let defaults = List<Loc * Expr * Ctx>()
            let mutable inner = start facts.Patterns[branch.Pat] next defaults
            // Services are looked for only once the pattern has matched: another branch can do without them.
            let services =
                [ for n, definition in facts.Services[branch] do
                      load ctx ctx.Services
                      ldint il (constructorId (Some definition))
                      il.Emit(OpCodes.Call, Member.method' typeof<Services> "Find")
                      yield n, { Loc = store ctx typeof<obj>; Known = None } ]
            let provide (ctx: Ctx) =
                { ctx with Locals = services |> List.fold (fun locals (n, binding) -> Map.add n binding locals) ctx.Locals }
            x.EmitDefaults [ for value, fallback, before in defaults -> value, fallback, provide before ]
            inner <- provide inner
            match branch.Guard with
            | Some guard ->
                mark inner (Ast.exprPos guard)
                x.Emit(inner, false, guard)
                il.Emit(OpCodes.Call, op "IsTrue")
                il.Emit(OpCodes.Brfalse, next)
            | None -> ()
            noteValue inner branch.Body
            x.Emit(inner, tail, branch.Body)
            if not tail then il.Emit(OpCodes.Br, finished)
            il.MarkLabel next
        throwNoMatch il
        il.MarkLabel finished

    /// Matches branches that take positional arguments against the locations of those arguments.
    member private x.EmitPositional(ctx: Ctx, tail: bool, branches: Branch list, values: Loc[]) =
        // A position that some branch has a default for can be left out, so it is null in the other branches.
        let omissible =
            set [ for branch in branches do
                      for q in facts.Patterns[branch.Pat].Parameters do
                          if q.Optional then q.Key ]
        x.EmitBranches(ctx, tail, branches, fun p fail defaults ->
            match p.Shape with
            | Fields(_, subs, _) ->
                subs
                |> List.indexed
                |> List.fold (fun c (i, (key, q)) ->
                    match q.Default with
                    | Some value ->
                        // The default takes the place of the argument, which the method does not use again.
                        let slot = c.IL.DeclareLocal typeof<obj>
                        load c values[i]
                        c.IL.Emit(OpCodes.Stloc, slot)
                        matchDefaulted c q (Local slot) value fail defaults
                    | None ->
                        if omissible.Contains key then
                            load c values[i]
                            c.IL.Emit(OpCodes.Brfalse, fail)
                        matchPattern c q values[i] fail defaults) ctx
            | _ -> failwith "A branch has no set pattern.")

    /// A call of a function that is written in place needs no closure.
    member private x.EmitMatch(ctx: Ctx, tail: bool, branches: Branch list, argument: Expr) =
        let elements =
            match argument with
            | Expr(_, Set items) -> positional items
            | _ -> None
        match elements, arityOf branches with
        | Some elements, Some arity when elements.Length = arity ->
            // Match the arguments directly, without creating a set.
            let values =
                [| for a in elements do
                       x.Emit(ctx, false, a)
                       yield store ctx typeof<obj> |]
            x.EmitPositional(ctx, tail, branches, values)
        | _ ->
            x.Emit(ctx, false, argument)
            let value = store ctx typeof<obj>
            x.EmitBranches(ctx, tail, branches, fun p fail defaults -> matchPattern ctx p value fail defaults)

    // ---- function definitions ----

    /// Creates the class of a function and the signatures of its methods, so that code can call it before its body
    /// exists. A static function is a top-level definition, which captures nothing.
    member private x.Declare(ctx: Ctx, name: string option, isStatic: bool, source: Expr) : Shell =
        let shown = match name with Some n -> Modules.display n | None -> "lambda"
        // A stack trace of a Native AOT program names functions. It leaves out those of the packages of the toolchain,
        // whose classes start with '$'.
        let (Expr(position, _)) = source
        let hidden = position.File < 0 || position.File < documents.Length && documents[position.File].IsNone
        let t = newClass (if hidden then "$" + shown else shown) typeof<Function>
        let constructor = t.DefineDefaultConstructor MethodAttributes.Public
        let captured =
            [ for n in Ast.free source do
                  if Some n <> name && ctx.Locals.ContainsKey n then
                      yield n, t.DefineField(n, typeof<obj>, FieldAttributes.Public) ]
        let arity, variadic =
            match source with
            | Expr(_, Fn(_, branches)) -> arityOf branches, false
            | Expr(_, External _) ->
                let m = facts.Externs[source]
                Some m.Parameters.Length, m.Variadic
            | _ -> invalidArg "source" "The expression is not a function."
        let waits = canWait source
        if waits then
            match source with
            | Expr(_, External _) -> waiters.Add source |> ignore
            | _ -> ()
        let direct =
            arity
            |> Option.map (fun arity ->
                let parameters = Array.append (Array.create arity typeof<obj>) [| typeof<Services> |]
                let attributes = if isStatic then publicStatic else MethodAttributes.Public ||| MethodAttributes.HideBySig
                let method' = t.DefineMethod(shown, attributes, (if waits then task else typeof<obj>), parameters)
                arity, (if waits then asynchronous method' else method'))
        let invoke =
            asynchronous (t.DefineMethod("Invoke", publicVirtual, task, [| typeof<SetValue>; typeof<Services> |]))
        t.DefineMethodOverride(invoke, Member.method' typeof<Function> "Invoke")
        { Class = t
          Constructor = constructor
          Name = name
          Captured = captured
          Static = isStatic
          Direct = direct
          Variadic = variadic
          Invoke = invoke
          Waits = waits
          Source = source }

    /// Creates the function value. The captured values are stored later.
    member private _.Instantiate(ctx: Ctx, shell: Shell) =
        ctx.IL.Emit(OpCodes.Newobj, shell.Constructor)

    /// 'Invoke' of a 'params' method: the fixed arguments, and the further positions of the set as an array.
    member private x.Collect(shell: Shell, arity: int, direct: MethodBuilder) =
        let il = shell.Invoke.GetILGenerator()
        let argument = il.DeclareLocal typeof<SetValue>
        x.Taken(il, x.Plan(shell.Source, arity))
        il.Emit(OpCodes.Stloc, argument)
        if not shell.Static then il.Emit OpCodes.Ldarg_0
        for i in 0 .. arity - 1 do
            il.Emit(OpCodes.Ldloc, argument)
            ldint il i
            il.Emit(OpCodes.Call, op (if i < arity - 1 then "Position" else "ArrayFrom"))
        il.Emit OpCodes.Ldarg_2
        il.Emit(OpCodes.Call, direct)
        if shell.Waits then await il
        il.Emit OpCodes.Ret

    /// How 'Invoke' takes its set, if the positions have names or can be left out [4.16].
    member private _.Plan(source: Expr, arity: int) : FieldBuilder option =
        let parameters = parametersOf source arity
        if parameters.IsEmpty then None
        else
            let variadic =
                match source with
                | Expr(_, External _) -> facts.Externs[source].Variadic
                | _ -> false
            let keys = [ for i in 0 .. (if variadic then arity - 1 else arity) - 1 -> KPos i ]
            let optional = set [ for p in parameters do if p.Optional then p.Key ]
            Some(plan None keys parameters optional (if variadic then 1 else 0))

    /// Loads the argument of 'Invoke' with the keys of the parameters.
    member private _.Taken(il: ILGenerator, plan: FieldBuilder option) =
        match plan with
        | Some field ->
            il.Emit(OpCodes.Ldsfld, field)
            il.Emit OpCodes.Ldarg_1
            il.Emit(OpCodes.Callvirt, Member.method' typeof<Parameters> "Take")
        | None -> il.Emit OpCodes.Ldarg_1

    /// The methods of 'Function' forward to the method that takes the arguments separately.
    member private x.Forward(shell: Shell, arity: int, direct: MethodBuilder) =
        let forward (il: ILGenerator) (argument: int -> unit) (services: int) =
            if not shell.Static then il.Emit OpCodes.Ldarg_0
            for i in 0 .. arity - 1 do argument i
            il.Emit(OpCodes.Ldarg, int16 services)
            il.Emit(OpCodes.Call, direct)
            if shell.Waits then await il
            il.Emit OpCodes.Ret
        let il = shell.Invoke.GetILGenerator()
        let values = il.DeclareLocal typeof<obj[]>
        x.Taken(il, x.Plan(shell.Source, arity))
        il.Emit(OpCodes.Callvirt, fields)
        il.Emit(OpCodes.Stloc, values)
        forward il (fun i ->
            il.Emit(OpCodes.Ldloc, values)
            ldint il i
            il.Emit OpCodes.Ldelem_Ref) 2
        if arity < applies.Length then
            let parameters = Array.append (Array.create arity typeof<obj>) [| typeof<Services> |]
            let apply = asynchronous (shell.Class.DefineMethod(applies[arity], publicVirtual, task, parameters))
            shell.Class.DefineMethodOverride(apply, Member.method' typeof<Function> applies[arity])
            let il = apply.GetILGenerator()
            forward il (fun i -> il.Emit(OpCodes.Ldarg, int16 (i + 1))) (arity + 1)

    /// Emits the methods of a function.
    member private x.Define(ctx: Ctx, shell: Shell) =
        let captured =
            Map.ofList [ for n, field in shell.Captured -> n, { Loc = Captured field; Known = (lookup ctx n).Known } ]
        // A closure refers to itself through its first argument.
        let captured =
            match shell.Name with
            | Some n when not shell.Static -> captured.Add(n, { Loc = Argument 0; Known = known shell })
            | _ -> captured
        let body (method': MethodBuilder) (isAsync: bool) (first: int) (services: int) (selfCalls: bool) =
            let il = method'.GetILGenerator()
            // A recursion that is too deep must end with an error that names the place.
            il.Emit(OpCodes.Call, Member.method' typeof<RuntimeHelpers> "EnsureSufficientExecutionStack")
            let start = il.DefineLabel()
            il.MarkLabel start
            // A task that computes for long lets others run here: every loop of i passes through the start of a function
            // that can come to call itself.
            let loops =
                selfCalls
                && (match shell.Direct with
                    | Some(_, direct) -> recursive shell.Source ctx direct
                    | None -> false)
            if shell.Waits || loops then
                let onward = il.DefineLabel()
                il.Emit(OpCodes.Call, Member.getter typeof<Scheduler> "Preempting")
                il.Emit(OpCodes.Brfalse, onward)
                if shell.Waits then
                    il.Emit(OpCodes.Call, Member.method' typeof<Scheduler> "Preempt")
                    il.Emit(OpCodes.Brfalse, onward)
                    il.Emit(OpCodes.Call, Member.getter typeof<Turn> "Next")
                    il.Emit(OpCodes.Call, (Member.method' typeof<AsyncHelpers> "UnsafeAwaitAwaiter").MakeGenericMethod typeof<Turn>)
                else
                    il.Emit(OpCodes.Call, Member.method' typeof<Scheduler> "Relinquish")
                il.MarkLabel onward
            { IL = il
              Globals = ctx.Globals
              Locals = captured
              Services = Argument services
              Frame = if selfCalls then Some { Method = method'; Start = start; First = first } else None
              Function = Some shell.Source
              Async = isAsync
              Ancestors = if selfCalls then method' :: ctx.Ancestors else ctx.Ancestors }
        match shell.Direct with
        | Some(arity, direct) ->
            if shell.Variadic then x.Collect(shell, arity, direct) else x.Forward(shell, arity, direct)
            let first = if shell.Static then 0 else 1
            let inner = body direct shell.Waits first (first + arity) true
            match shell.Source with
            | Expr(_, Fn(_, branches)) ->
                // Name the parameters after the first branch, for debuggers.
                match facts.Patterns[branches.Head.Pat].Shape with
                | Fields(_, subs, _) ->
                    for i, (_, q) in List.indexed subs do
                        match q.Shape with
                        | Name n
                        | Annotated(Some n, _) ->
                            direct.DefineParameter(i + 1, ParameterAttributes.None, Modules.display n) |> ignore
                        | _ -> ()
                | _ -> ()
                x.EmitPositional(inner, true, branches, Array.init arity (fun i -> Argument(first + i)))
            | _ -> x.EmitExternal(inner, shell.Source, Array.init arity (fun i -> Argument(first + i)))
        | None ->
            match shell.Source with
            | Expr(_, Fn(_, branches)) ->
                // 'Invoke' returns a task whether or not the function can wait.
                let inner = body shell.Invoke true 1 2 false
                x.EmitBranches(inner, true, branches, fun p fail defaults ->
                    matchPattern inner p (Argument 1) fail defaults)
            | _ -> failwith "A method of a region takes positional arguments."

    /// Calls the method of a foreign region [6.4].
    member private x.EmitExternal(ctx: Ctx, source: Expr, arguments: Loc[]) =
        let il = ctx.IL
        let m = facts.Externs[source]
        // A function that the region receives runs with the services of this call.
        let services () = load ctx ctx.Services
        for i, marshal in List.indexed m.Parameters do
            load ctx arguments[i]
            x.ToClr(il, marshal, Some services)
        for service in m.Services do
            match facts.Structs[service] with
            | ByFields(d, _) ->
                load ctx ctx.Services
                ldint il (constructorId d)
                il.Emit(OpCodes.Call, Member.method' typeof<Services> "Find")
            | _ -> invalidOp "A service has a nominal type."
            x.ToClr(il, Interop.MStruct service, None)
        il.Emit(OpCodes.Call, m.Method)
        x.FromClr(il, m.Result, m.Method.ReturnType)
        il.Emit OpCodes.Ret

    // ---- blocks [3.10] [3.11] ----

    /// The constructor that a type definition defines, with its shape and number of elements.
    member private _.Constructor(statement: Stmt) =
        match statement with
        | TypeDef(_, n, _, _) ->
            let d = facts.TypeDefs[statement]
            if not d.IsNominal then None
            else
                match d.Body with
                | Some(Con(_, keys, _)) -> Some(n, shape (Some d) keys, keys.Length)
                | _ -> failwith "A constructed type has no set."
        | _ -> None

    /// Evaluates a binding whose right side is not a function, and stores the names that it defines.
    member private x.EmitBinding(ctx: Ctx, pattern: Pattern, body: Expr, targets: IReadOnlyDictionary<string, Loc>) =
        let il = ctx.IL
        mark ctx (Ast.patPos pattern)
        x.Emit(ctx, false, body)
        let value = store ctx typeof<obj>
        let failed = il.DefineLabel()
        let matched = il.DefineLabel()
        let defaults = List<Loc * Expr * Ctx>()
        let bound = matchPattern ctx facts.Patterns[pattern] value failed defaults
        x.EmitDefaults defaults
        for n in Ast.patNames pattern do
            load bound (lookup bound n).Loc
            save ctx targets[n]
        il.Emit(OpCodes.Br, matched)
        il.MarkLabel failed
        throwNoMatch il
        il.MarkLabel matched

    /// Emits the statements of a block inside a function. Returns the context in which its value is computed.
    member private x.EmitLocals(ctx: Ctx, statements: Stmt list) : Ctx =
        let il = ctx.IL
        let mutable ctx = ctx
        for statement in statements do
            match x.Constructor statement with
            | Some(n, shapeField, arity) ->
                il.Emit(OpCodes.Ldsfld, shapeField)
                il.Emit(OpCodes.Call, op "Constructor")
                let binding = { Loc = store ctx typeof<obj>; Known = Some(Construct(shapeField, arity)) }
                ctx <- { ctx with Locals = ctx.Locals.Add(n, binding) }
            | None -> ()
        // Declare every name first, so that functions can refer to each other.
        let targets =
            readOnlyDict [ for statement in statements do
                               match statement with
                               | Let(_, p, _) ->
                                   for n in Ast.patNames p ->
                                       let local = il.DeclareLocal typeof<obj>
                                       local.SetLocalSymInfo(Modules.display n)
                                       n, Local local
                               | _ -> () ]
        for pair in targets do
            ctx <- { ctx with Locals = ctx.Locals.Add(pair.Key, { Loc = pair.Value; Known = None }) }
        let shells =
            [ for statement in statements do
                  match statement with
                  | Let(_, _, body) when isDefinition statement ->
                      let n = definedName statement
                      yield n, x.Declare(ctx, Some n, false, body)
                  | _ -> () ]
        for n, shell in shells do
            ctx <- { ctx with Locals = ctx.Locals.Add(n, { Loc = targets[n]; Known = known shell }) }
        for _, shell in shells do
            shell.Direct |> Option.iter (fun (_, method') -> definitions[method'] <- struct (shell.Source, ctx))
        for n, shell in shells do
            x.Instantiate(ctx, shell)
            save ctx targets[n]
        for _, shell in shells do x.Define(ctx, shell)
        let pending = HashSet<string>(targets.Keys)
        for n, _ in shells do pending.Remove n |> ignore
        // Stores the values that are now available in the functions that capture them.
        let capture (available: string -> bool) =
            for owner, shell in shells do
                for n, field in shell.Captured do
                    if available n then
                        load ctx targets[owner]
                        il.Emit(OpCodes.Castclass, shell.Class)
                        load ctx (lookup ctx n).Loc
                        il.Emit(OpCodes.Stfld, field)
        capture (pending.Contains >> not)
        for statement in statements do
            match statement with
            | Do(pos, e) ->
                mark ctx pos
                note ctx pos
                x.Emit(ctx, false, e)
                il.Emit OpCodes.Pop
            | Let(pos, pattern, body) when not (isDefinition statement) ->
                note ctx pos
                x.EmitBinding(ctx, pattern, body, targets)
                let defined = Ast.patNames pattern
                capture (fun n -> List.contains n defined)
            | _ -> ()
        ctx

    /// Emits the statements of a top-level block. Each definition is a static field, because it is evaluated once.
    member private x.EmitGlobals(ctx: Ctx, statements: Stmt list) : Ctx =
        let il = ctx.IL
        let mutable ctx = ctx
        for statement in statements do
            match x.Constructor statement with
            | Some(n, shapeField, arity) ->
                let field = newGlobal n
                il.Emit(OpCodes.Ldsfld, shapeField)
                il.Emit(OpCodes.Call, op "Constructor")
                il.Emit(OpCodes.Stsfld, field)
                let binding = { Loc = Global field; Known = Some(Construct(shapeField, arity)) }
                ctx <- { ctx with Globals = ctx.Globals.Add(n, binding) }
            | None -> ()
        let targets =
            readOnlyDict [ for statement in statements do
                               match statement with
                               | Let(_, p, _) -> for n in Ast.patNames p -> n, Global(newGlobal n)
                               | _ -> () ]
        for pair in targets do
            ctx <- { ctx with Globals = ctx.Globals.Add(pair.Key, { Loc = pair.Value; Known = None }) }
        let shells =
            [ for statement in statements do
                  match statement with
                  | Let(_, _, body) when isDefinition statement ->
                      let n = definedName statement
                      yield n, x.Declare(ctx, Some n, true, body)
                  | _ -> () ]
        for n, shell in shells do
            ctx <- { ctx with Globals = ctx.Globals.Add(n, { Loc = targets[n]; Known = known shell }) }
        for _, shell in shells do
            shell.Direct |> Option.iter (fun (_, method') -> definitions[method'] <- struct (shell.Source, ctx))
        for n, shell in shells do
            x.Define(ctx, shell)
            x.Instantiate(ctx, shell)
            save ctx targets[n]
        // 'show' calls the function with the values of these types [5.8].
        for statement in statements do
            match facts.Sources.TryGetValue statement with
            | true, definitions ->
                load ctx targets[definedName statement]
                let source = typeof<Func<obj, string>>
                match Interop.toClr source with
                | Some marshal -> x.ToClr(il, marshal, None)
                | None -> invalidOp "'show' cannot call the function."
                let show = il.DeclareLocal source
                il.Emit(OpCodes.Stloc, show)
                for d in definitions do
                    match d.Body with
                    | Some(Con(_, keys, _)) ->
                        il.Emit(OpCodes.Ldsfld, shape (Some d) keys)
                        il.Emit(OpCodes.Ldloc, show)
                        il.Emit(OpCodes.Callvirt, Member.method' typeof<Shape> "set_Source")
                    | _ -> failwith "A constructed type has no set."
            | _ -> ()
        for statement in statements do
            match statement with
            | Do(pos, e) ->
                mark ctx pos
                x.Emit(ctx, false, e)
                il.Emit OpCodes.Pop
            | Let(_, pattern, body) when not (isDefinition statement) ->
                x.EmitBinding(ctx, pattern, body, targets)
            | _ -> ()
        ctx

    // ---- .NET [6.4] ----

    /// Makes an array of the elements of the array on the stack, each converted, in a method that converts all such arrays.
    member private x.Each
        (il: ILGenerator, element: Interop.Marshal, source: Type, target: Type, services: (unit -> unit) option) =
        let key = struct (element, source, target)
        let method' =
            match arrays.TryGetValue key with
            | true, method' -> method'
            | _ ->
                let method' =
                    programType.DefineMethod(
                        $"Array{arrays.Count}", publicStatic, target.MakeArrayType(), [| source.MakeArrayType(); typeof<Services> |])
                arrays[key] <- method'
                let il = method'.GetILGenerator()
                let made = il.DeclareLocal(target.MakeArrayType())
                let index = il.DeclareLocal typeof<int>
                let next = il.DefineLabel()
                let test = il.DefineLabel()
                let length () =
                    il.Emit OpCodes.Ldarg_0
                    il.Emit OpCodes.Ldlen
                    il.Emit OpCodes.Conv_I4
                length ()
                il.Emit(OpCodes.Newarr, target)
                il.Emit(OpCodes.Stloc, made)
                il.Emit(OpCodes.Br, test)
                il.MarkLabel next
                il.Emit(OpCodes.Ldloc, made)
                il.Emit(OpCodes.Ldloc, index)
                il.Emit OpCodes.Ldarg_0
                il.Emit(OpCodes.Ldloc, index)
                // What C# writes for 'bool', because ILVerify takes its elements for bytes.
                if source = typeof<bool> then il.Emit OpCodes.Ldelem_U1 else il.Emit(OpCodes.Ldelem, source)
                if target = typeof<obj> then x.FromClr(il, element, source)
                else x.ToClr(il, element, Some(fun () -> il.Emit OpCodes.Ldarg_1))
                if target = typeof<bool> then il.Emit OpCodes.Stelem_I1 else il.Emit(OpCodes.Stelem, target)
                il.Emit(OpCodes.Ldloc, index)
                ldint il 1
                il.Emit OpCodes.Add
                il.Emit(OpCodes.Stloc, index)
                il.MarkLabel test
                il.Emit(OpCodes.Ldloc, index)
                length ()
                il.Emit(OpCodes.Blt, next)
                il.Emit(OpCodes.Ldloc, made)
                il.Emit OpCodes.Ret
                method'
        match services with
        | Some push -> push ()
        | None -> il.Emit OpCodes.Ldnull
        il.Emit(OpCodes.Call, method')

    /// The method that makes the struct of a value. A struct can contain itself, so each has a method.
    member private x.StructToClr(clr: Type) : MethodBuilder =
        match toStructs.TryGetValue clr with
        | true, method' -> method'
        | _ ->
            let method' =
                programType.DefineMethod(
                    $"ToClr{toStructs.Count}", publicStatic, Interop.erased clr, [| typeof<obj>; typeof<Services> |])
            toStructs[clr] <- method'
            let il = method'.GetILGenerator()
            let services = Some(fun () -> il.Emit OpCodes.Ldarg_1)
            /// Pushes the elements of the set in the order in which .NET takes them.
            let elements (fields: Part list) =
                if not fields.IsEmpty then
                    let data = il.DeclareLocal typeof<obj[]>
                    il.Emit OpCodes.Ldarg_0
                    castSet il
                    il.Emit(OpCodes.Callvirt, Member.getter typeof<SetValue> "Fields")
                    il.Emit(OpCodes.Stloc, data)
                    let keys = List.sort (keysOfParts fields)
                    for key, _, toClr, _ in fields do
                        il.Emit(OpCodes.Ldloc, data)
                        ldint il (List.findIndex ((=) key) keys)
                        il.Emit OpCodes.Ldelem_Ref
                        x.ToClr(il, toClr, services)
            match facts.Structs[clr] with
            | ByFields(_, fields) ->
                elements fields
                let erased = Interop.erased clr
                match erased.GetConstructors() with
                | [| constructor |] -> il.Emit(OpCodes.Newobj, constructor)
                // The empty tuple has none.
                | _ ->
                    let empty = il.DeclareLocal erased
                    il.Emit(OpCodes.Ldloca, empty)
                    il.Emit(OpCodes.Initobj, erased)
                    il.Emit(OpCodes.Ldloc, empty)
                il.Emit OpCodes.Ret
            | ByNames(_, cases) ->
                cases |> List.iteri (fun i (d, constructor, fields) ->
                    let next = il.DefineLabel()
                    if i < cases.Length - 1 then x.TestShape(il, Some d, keysOfParts fields, next)
                    elements fields
                    il.Emit(OpCodes.Call, constructor)
                    il.Emit OpCodes.Ret
                    il.MarkLabel next)
            | ByCases cases ->
                // A type parameter takes what no other case does.
                let exact, others = cases |> List.partition (fun (_, toClr, _) -> toClr <> Interop.MOpaque)
                let ordered = exact @ others
                ordered |> List.iteri (fun i (constructor, toClr, _) ->
                    let next = il.DefineLabel()
                    // The type of the value says that it is one of the cases, so it is the last one if it is no other.
                    if i < ordered.Length - 1 then x.Test(il, toClr, next)
                    il.Emit OpCodes.Ldarg_0
                    x.ToClr(il, toClr, services)
                    il.Emit(OpCodes.Newobj, constructor)
                    il.Emit OpCodes.Ret
                    il.MarkLabel next)
            method'

    /// Continues at 'next' if the argument is not a set with these keys that the constructor of a nominal type made, or none.
    member private _.TestShape(il: ILGenerator, d: Def option, keys: Key list, next: Label) =
        il.Emit OpCodes.Ldarg_0
        il.Emit(OpCodes.Isinst, typeof<SetValue>)
        il.Emit(OpCodes.Brfalse, next)
        il.Emit OpCodes.Ldarg_0
        castSet il
        il.Emit(OpCodes.Callvirt, Member.getter typeof<SetValue> "Shape")
        il.Emit(OpCodes.Ldsfld, shape d keys)
        il.Emit(OpCodes.Bne_Un, next)

    /// Continues at 'next' if the argument is not a value that crosses as this one does.
    member private x.Test(il: ILGenerator, marshal: Interop.Marshal, next: Label) =
        let isinst (clr: Type) =
            il.Emit OpCodes.Ldarg_0
            il.Emit(OpCodes.Isinst, clr)
            il.Emit(OpCodes.Brfalse, next)
        let any (tests: (Label -> unit) list) =
            let found = il.DefineLabel()
            for test in tests do
                let other = il.DefineLabel()
                test other
                il.Emit(OpCodes.Br, found)
                il.MarkLabel other
            il.Emit(OpCodes.Br, next)
            il.MarkLabel found
        match marshal with
        | Interop.MInt -> isinst typeof<int64>
        | Interop.MFloat -> isinst typeof<double>
        | Interop.MString -> isinst typeof<string>
        | Interop.MBytes -> isinst typeof<Bytes>
        | Interop.MArray _ -> isinst typeof<obj[]>
        | Interop.MFunction _ -> isinst typeof<Function>
        | Interop.MObject clr -> isinst clr
        | Interop.MBoolean ->
            il.Emit OpCodes.Ldarg_0
            il.Emit(OpCodes.Call, op "IsBool")
            il.Emit(OpCodes.Brfalse, next)
        | Interop.MStruct clr ->
            match facts.Structs[clr] with
            | ByFields(d, fields) -> x.TestShape(il, d, keysOfParts fields, next)
            | ByCases cases -> any [ for _, toClr, _ in cases -> fun next -> x.Test(il, toClr, next) ]
            | ByNames(_, cases) -> any [ for d, _, fields in cases -> fun next -> x.TestShape(il, Some d, keysOfParts fields, next) ]
        | Interop.MOpaque -> ()
        | Interop.MUnit
        | Interop.MCallable _
        | Interop.MTask _ -> invalidOp "A union has no such case."

    /// The method that makes a value of the struct that stands for it.
    member private x.StructFromClr(clr: Type) : MethodBuilder =
        match fromStructs.TryGetValue clr with
        | true, method' -> method'
        | _ ->
            let erased = Interop.erased clr
            let method' = programType.DefineMethod($"FromClr{fromStructs.Count}", publicStatic, typeof<obj>, [| erased |])
            fromStructs[clr] <- method'
            let il = method'.GetILGenerator()
            /// Pushes a member of the argument. A class has those of its cases in classes that derive from it.
            let get (m: Reflection.MemberInfo) : Type =
                match m with
                | :? Reflection.FieldInfo as field ->
                    il.Emit OpCodes.Ldarg_0
                    il.Emit(OpCodes.Ldfld, field)
                    field.FieldType
                | :? Reflection.PropertyInfo as property ->
                    let getter = nonNull (property.GetGetMethod())
                    if erased.IsValueType then
                        il.Emit(OpCodes.Ldarga, 0s)
                        il.Emit(OpCodes.Call, getter)
                    else
                        il.Emit OpCodes.Ldarg_0
                        let owner = nonNull property.DeclaringType
                        if owner <> erased then il.Emit(OpCodes.Castclass, owner)
                        il.Emit(OpCodes.Callvirt, getter)
                    property.PropertyType
                | :? Reflection.MethodInfo as method' ->
                    il.Emit OpCodes.Ldarg_0
                    il.Emit(OpCodes.Call, method')
                    method'.ReturnType
                | _ -> invalidOp "Only a field, a property, and a method have a value."
            /// Returns the set that these members of the argument make.
            let made (d: Def option) (fields: Part list) =
                let ctx =
                    { IL = il; Globals = Map.empty; Locals = Map.empty; Services = Argument 0; Frame = None; Function = None
                      Async = false; Ancestors = [] }
                let ordered = fields |> List.sortBy (fun (key, _, _, _) -> key)
                newSet ctx (shape d (keysOfParts ordered)) ordered.Length (fun i ->
                    let _, m, _, fromClr = ordered[i]
                    x.FromClr(il, fromClr, get m))
                il.Emit OpCodes.Ret
            match facts.Structs[clr] with
            | ByFields(d, fields) -> made d fields
            | ByNames(tag, cases) ->
                let number = il.DeclareLocal typeof<int>
                // F# represents some cases, such as 'None', as null, and has a static method that takes it.
                match tag with
                | :? Reflection.PropertyInfo when not erased.IsValueType ->
                    il.Emit OpCodes.Ldarg_0
                    il.Emit(OpCodes.Call, conversion "Opaque")
                    il.Emit OpCodes.Pop
                | _ -> ()
                get tag |> ignore
                il.Emit(OpCodes.Stloc, number)
                cases |> List.iteri (fun i (d, _, fields) ->
                    let next = il.DefineLabel()
                    if i < cases.Length - 1 then
                        il.Emit(OpCodes.Ldloc, number)
                        ldint il i
                        il.Emit(OpCodes.Bne_Un, next)
                    made (Some d) fields
                    il.MarkLabel next)
            | ByCases cases ->
                let value = il.DeclareLocal typeof<obj>
                get (nonNull (erased.GetProperty "Value")) |> ignore
                // The default value of a union holds nothing.
                il.Emit(OpCodes.Call, conversion "Opaque")
                il.Emit(OpCodes.Stloc, value)
                let exact, others = cases |> List.partition (fun (_, _, fromClr) -> fromClr <> Interop.MOpaque)
                let ordered = exact @ others
                ordered |> List.iteri (fun i (constructor, _, fromClr) ->
                    let case = (constructor.GetParameters()[0]).ParameterType
                    let next = il.DefineLabel()
                    if i < ordered.Length - 1 then
                        il.Emit(OpCodes.Ldloc, value)
                        il.Emit(OpCodes.Isinst, case)
                        il.Emit(OpCodes.Brfalse, next)
                    il.Emit(OpCodes.Ldloc, value)
                    il.Emit(OpCodes.Unbox_Any, case)
                    x.FromClr(il, fromClr, case)
                    il.Emit OpCodes.Ret
                    il.MarkLabel next)
            method'

    /// Converts the i value on the stack. 'services' pushes the services that a converted function runs with.
    member private x.ToClr(il: ILGenerator, marshal: Interop.Marshal, services: (unit -> unit) option) =
        match marshal with
        | Interop.MInt -> il.Emit(OpCodes.Unbox_Any, typeof<int64>)
        | Interop.MFloat -> il.Emit(OpCodes.Unbox_Any, typeof<double>)
        | Interop.MString -> il.Emit(OpCodes.Castclass, typeof<string>)
        | Interop.MBoolean -> il.Emit(OpCodes.Call, op "IsTrue")
        | Interop.MUnit -> il.Emit OpCodes.Pop
        | Interop.MBytes -> il.Emit(OpCodes.Call, conversion "CopyBytes")
        | Interop.MArray(element, item, isShared) ->
            il.Emit(OpCodes.Castclass, typeof<obj[]>)
            match element with
            | _ when item = typeof<obj> -> if not isShared then il.Emit(OpCodes.Call, conversion "Copy")
            | Interop.MInt
            | Interop.MFloat
            | Interop.MString
            | Interop.MObject _ -> il.Emit(OpCodes.Call, (conversion "Unboxed").MakeGenericMethod item)
            | _ -> x.Each(il, element, typeof<obj>, item, services)
            if isShared then il.Emit(OpCodes.Call, asShared "AsImmutableArray" item)
        | Interop.MStruct clr ->
            match services with
            | Some push -> push ()
            | None -> il.Emit OpCodes.Ldnull
            il.Emit(OpCodes.Call, x.StructToClr clr)
        | Interop.MFunction(delegateType, parameters, result, needs) ->
            // A class that holds the i function. Its method is the target of the delegate.
            let t = newClass "Callback" typeof<obj>
            let target = t.DefineField("function", typeof<Function>, FieldAttributes.Public)
            let captured = t.DefineField("services", typeof<Services>, FieldAttributes.Public)
            let constructor = t.DefineDefaultConstructor MethodAttributes.Public
            let invoke = nonNull (delegateType.GetMethod "Invoke")
            let types = [| for p in invoke.GetParameters() -> p.ParameterType |]
            let method' = t.DefineMethod("Invoke", MethodAttributes.Public ||| MethodAttributes.HideBySig, invoke.ReturnType, types)
            // A delegate that returns a task waits without a thread.
            match result with
            | Interop.MTask _ -> asynchronous method' |> ignore
            | _ -> ()
            let body = method'.GetILGenerator()
            // A signature without a task holds its thread until the function ends, so the function must not yield
            // while it runs on it. The block is entered with nothing on the stack, as IL requires.
            let pinned =
                match result with
                | Interop.MTask _ -> None
                | _ ->
                    let call = body.DeclareLocal task
                    body.Emit(OpCodes.Call, Member.method' typeof<Scheduler> "Pin")
                    body.BeginExceptionBlock() |> ignore
                    Some call
            body.Emit OpCodes.Ldarg_0
            body.Emit(OpCodes.Ldfld, target)
            let inner =
                { IL = body; Globals = Map.empty; Locals = Map.empty; Services = Argument 0; Frame = None; Function = None
                  Async = true; Ancestors = [] }
            let argument (i: int) =
                body.Emit(OpCodes.Ldarg, int16 (i + 1))
                x.FromClr(body, parameters[i], types[i])
            let arguments = types.Length - needs
            // Up to three arguments are passed as they are, without a set.
            let direct = arguments < applies.Length
            if direct then
                for i in 0 .. arguments - 1 do argument i
            else newSet inner (shape None [ for i in 0 .. arguments - 1 -> KPos i ]) arguments argument
            body.Emit OpCodes.Ldarg_0
            body.Emit(OpCodes.Ldfld, captured)
            for i in arguments .. types.Length - 1 do
                argument i
                body.Emit(OpCodes.Call, Member.method' typeof<Services> "Add")
            let apply = Member.method' typeof<Function> (if direct then applies[arguments] else "Invoke")
            body.Emit(OpCodes.Callvirt, apply)
            match result, pinned with
            | Interop.MTask(_, yielded), _ ->
                await body
                force inner
                x.ToClr(body, yielded, None)
            | _, Some call ->
                // The thread waits if the function does.
                let wait = Member.method' typeof<Scheduler> "Wait"
                body.Emit(OpCodes.Stloc, call)
                body.BeginFinallyBlock()
                body.Emit(OpCodes.Call, Member.method' typeof<Scheduler> "Unpin")
                body.EndExceptionBlock()
                body.Emit(OpCodes.Ldloc, call)
                body.Emit(OpCodes.Call, wait)
                let done' = body.DefineLabel()
                body.Emit OpCodes.Dup
                body.Emit(OpCodes.Isinst, typeof<Pending>)
                body.Emit(OpCodes.Brfalse, done')
                body.Emit(OpCodes.Call, forceMethod)
                body.Emit(OpCodes.Call, wait)
                body.MarkLabel done'
                x.ToClr(body, result, None)
            | _, None -> invalidOp "A signature without a task pins the thread."
            body.Emit OpCodes.Ret
            il.Emit(OpCodes.Castclass, typeof<Function>)
            let function' = il.DeclareLocal typeof<Function>
            il.Emit(OpCodes.Stloc, function')
            il.Emit(OpCodes.Newobj, constructor)
            il.Emit OpCodes.Dup
            il.Emit(OpCodes.Ldloc, function')
            il.Emit(OpCodes.Stfld, target)
            match services with
            | Some push ->
                il.Emit OpCodes.Dup
                push ()
                il.Emit(OpCodes.Stfld, captured)
            | None -> ()
            il.Emit(OpCodes.Ldftn, method')
            il.Emit(OpCodes.Newobj, nonNull (delegateType.GetConstructor [| typeof<obj>; typeof<nativeint> |]))
        | Interop.MCallable _ -> invalidOp "A delegate that takes delegates comes from .NET."
        | Interop.MTask _ -> invalidOp "An i value is not a .NET task."
        | Interop.MObject t ->
            if t.IsValueType then il.Emit(OpCodes.Unbox_Any, t)
            elif t <> typeof<obj> then il.Emit(OpCodes.Castclass, t)
        | Interop.MOpaque -> ()

    member private x.FromClr(il: ILGenerator, marshal: Interop.Marshal, clr: Type) =
        match marshal with
        | Interop.MStruct clr -> il.Emit(OpCodes.Call, x.StructFromClr clr)
        | Interop.MUnit -> il.Emit(OpCodes.Call, Member.getter typeof<Operations> "Unit")
        | Interop.MCallable(delegateType, parameters, result) ->
            // A function class that holds the delegate. Its methods convert the arguments and call it.
            let t = newClass "$Adapter" typeof<Function>
            let target = t.DefineField("target", delegateType, FieldAttributes.Public)
            let constructor = t.DefineDefaultConstructor MethodAttributes.Public
            let invoke = nonNull (delegateType.GetMethod "Invoke")
            let define (name: string) (types: Type[]) (argument: ILGenerator -> int -> unit) =
                let method' = asynchronous (t.DefineMethod(name, publicVirtual, task, types))
                t.DefineMethodOverride(method', Member.method' typeof<Function> name)
                let body = method'.GetILGenerator()
                body.Emit OpCodes.Ldarg_0
                body.Emit(OpCodes.Ldfld, target)
                parameters
                |> List.iteri (fun i parameter ->
                    argument body i
                    x.ToClr(body, parameter, None))
                body.Emit(OpCodes.Callvirt, invoke)
                x.FromClr(body, result, invoke.ReturnType)
                body.Emit OpCodes.Ret
            if parameters.Length < applies.Length then
                let types = Array.append (Array.create parameters.Length typeof<obj>) [| typeof<Services> |]
                define applies[parameters.Length] types (fun body i -> body.Emit(OpCodes.Ldarg, int16 (i + 1)))
            define "Invoke" [| typeof<SetValue>; typeof<Services> |] (fun body i ->
                body.Emit OpCodes.Ldarg_1
                body.Emit(OpCodes.Callvirt, fields)
                ldint body i
                body.Emit OpCodes.Ldelem_Ref)
            il.Emit(OpCodes.Castclass, delegateType)
            let value = il.DeclareLocal delegateType
            il.Emit(OpCodes.Stloc, value)
            il.Emit(OpCodes.Newobj, constructor)
            il.Emit OpCodes.Dup
            il.Emit(OpCodes.Ldloc, value)
            il.Emit(OpCodes.Stfld, target)
        | Interop.MTask(taskType, yielded) ->
            il.Emit(OpCodes.Call, awaiter taskType)
            x.FromClr(il, yielded, (Interop.awaited taskType).Value)
        | Interop.MArray(element, item, isShared) ->
            if isShared then il.Emit(OpCodes.Call, asShared "AsArray" item)
            il.Emit(OpCodes.Call, conversion "Opaque")
            match element with
            | Interop.MOpaque when isShared -> ()
            | _ ->
                il.Emit(OpCodes.Castclass, item.MakeArrayType())
                match element with
                | Interop.MOpaque -> il.Emit(OpCodes.Call, conversion "Copy")
                | Interop.MInt -> il.Emit(OpCodes.Call, conversion "Integers")
                | Interop.MFloat
                | Interop.MString -> il.Emit(OpCodes.Call, (conversion "Boxed").MakeGenericMethod item)
                | Interop.MObject _ when item <> typeof<obj> ->
                    il.Emit(OpCodes.Call, (conversion "Boxed").MakeGenericMethod item)
                | _ -> x.Each(il, element, item, typeof<obj>, None)
        | Interop.MInt -> il.Emit(OpCodes.Call, op "Int")
        | Interop.MBoolean -> il.Emit(OpCodes.Call, op "Bool")
        | Interop.MBytes -> il.Emit(OpCodes.Call, conversion "BytesOf")
        // What the class of the value decides.
        | Interop.MObject t when t = typeof<obj> -> il.Emit(OpCodes.Call, conversion "FromClr")
        | _ ->
            if clr.IsValueType then il.Emit(OpCodes.Box, clr)
            else il.Emit(OpCodes.Call, conversion "Opaque")

    /// Emits 'Force', which makes the calls that functions left in tail position, one after another.
    member private _.EmitForce() =
        let il = forceMethod.GetILGenerator()
        let pending = il.DeclareLocal typeof<Pending>
        let again = il.DefineLabel()
        let finished = il.DefineLabel()
        il.MarkLabel again
        il.Emit OpCodes.Ldarg_0
        il.Emit(OpCodes.Isinst, typeof<Pending>)
        il.Emit(OpCodes.Stloc, pending)
        il.Emit(OpCodes.Ldloc, pending)
        il.Emit(OpCodes.Brfalse, finished)
        let get (name: string) =
            il.Emit(OpCodes.Ldloc, pending)
            il.Emit(OpCodes.Callvirt, Member.getter typeof<Pending> name)
        let call (name: string) =
            get "Services"
            il.Emit(OpCodes.Callvirt, Member.method' typeof<Function> name)
            await il
            il.Emit(OpCodes.Starg, 0s)
            il.Emit(OpCodes.Br, again)
        let counted = [| for _ in applies -> il.DefineLabel() |]
        get "Count"
        il.Emit(OpCodes.Switch, counted)
        get "Target"
        get "A"
        castSet il
        call "Invoke"
        for count, label in Array.indexed counted do
            il.MarkLabel label
            get "Target"
            for argument in Array.truncate count [| "A"; "B"; "C" |] do get argument
            call applies[count]
        il.MarkLabel finished
        il.Emit OpCodes.Ldarg_0
        il.Emit OpCodes.Ret

    member private _.PredefinedShape(id: int, typeName: string, positions: int) : FieldBuilder =
        let key = struct (id, typeName, positions, "")
        match shapes.TryGetValue key with
        | true, field -> field
        | _ ->
            let field = shapesType.DefineField($"S{shapes.Count}", typeof<Shape>, FieldAttributes.Public ||| FieldAttributes.Static)
            shapes[key] <- field
            field

    /// The functions that can wait: those that call a function value or a method that returns a task, and those that
    /// call one that can.
    member _.Waiting() : HashSet<Expr> =
        let callers = Dictionary<Expr, List<Expr>>(HashIdentity.Reference)
        for pair in callees do
            for target in pair.Value do
                match callers.TryGetValue target with
                | true, found -> found.Add pair.Key
                | _ -> callers[target] <- List<Expr>([ pair.Key ])
        let found = HashSet<Expr>(waiters, HashIdentity.Reference)
        let pending = Stack<Expr>(waiters)
        while pending.Count > 0 do
            match callers.TryGetValue(pending.Pop()) with
            | true, sources ->
                for source in sources do
                    if found.Add source then pending.Push source
            | _ -> ()
        found

    /// Emits the definitions of each module as a method of its own, which this one calls. In one method for all of them,
    /// the code would grow with the square of the program, because .NET does not optimize a method of that size, and
    /// then keeps every local variable at every place where it waits.
    member private x.EmitModules(ctx: Ctx, statements: Stmt list) : Ctx =
        let file (Let({ File = file }, _, _) | Do({ File = file }, _) | TypeDef({ File = file }, _, _, _)) = file
        let modules =
            List.foldBack (fun statement modules ->
                match modules with
                | (next :: _ as same) :: others when file next = file statement -> (statement :: same) :: others
                | _ -> [ statement ] :: modules) statements []
        (ctx, modules) ||> List.fold (fun ctx statements ->
            parts <- parts + 1
            let define = asynchronous (programType.DefineMethod($"Define{parts}", publicStatic, task, Type.EmptyTypes))
            let il = define.GetILGenerator()
            let services = il.DeclareLocal typeof<Services>
            il.Emit OpCodes.Ldnull
            il.Emit(OpCodes.Stloc, services)
            let inner = x.EmitGlobals({ ctx with IL = il; Services = Local services }, statements)
            il.Emit OpCodes.Ldnull
            il.Emit OpCodes.Ret
            ctx.IL.Emit(OpCodes.Call, define)
            await ctx.IL
            ctx.IL.Emit OpCodes.Pop
            { ctx with Globals = inner.Globals })

    /// Emits the code of the program. The expression is the body of the static method '$Program.Run'.
    member x.Walk(root: Expr, predefined: (string * Predefinition * (ILGenerator -> unit)) list) : MethodBuilder =
        let run = asynchronous (programType.DefineMethod("Run", publicStatic, task, Type.EmptyTypes))
        let il = run.GetILGenerator()
        il.Emit OpCodes.Ldnull
        let services = il.DeclareLocal typeof<Services>
        il.Emit(OpCodes.Stloc, services)
        let mutable ctx =
            { IL = il; Globals = Map.empty; Locals = Map.empty; Services = Local services; Frame = None; Function = None
              Async = true; Ancestors = [] }
        for n, known, value in predefined do
            let field = newGlobal n
            let known =
                match known with
                | Constructs(id, typeName, positions) ->
                    let shapeField = x.PredefinedShape(id, typeName, positions)
                    il.Emit(OpCodes.Ldsfld, shapeField)
                    il.Emit(OpCodes.Call, op "Constructor")
                    Construct(shapeField, positions)
                | Primitive known ->
                    value il
                    known
            il.Emit(OpCodes.Stsfld, field)
            ctx <- { ctx with Globals = ctx.Globals.Add(n, { Loc = Global field; Known = Some known }) }
        // The blocks that enclose the program are evaluated once, so their names are global.
        let rec enter (ctx: Ctx) (e: Expr) =
            match e with
            | Expr(_, Block(statements, last)) -> enter (x.EmitModules(ctx, statements)) last
            | _ ->
                mark ctx (Ast.exprPos e)
                x.Emit(ctx, false, e)
        enter ctx root
        il.Emit OpCodes.Ret
        x.EmitForce()
        run

    /// The statements of which the program notes that they have run, in the order of the notes.
    member _.Noted : Pos[] = [| for pair in noted |> Seq.sortBy _.Value -> pair.Key |]

    /// The assembly of the code that 'Walk' emitted.
    member x.Image(run: MethodBuilder) : byte[] =
        let main = programType.DefineMethod("Main", publicStatic, typeof<int>, [| typeof<string[]> |])
        let m = main.GetILGenerator()
        m.Emit OpCodes.Ldnull
        m.Emit(OpCodes.Ldftn, run)
        m.Emit(OpCodes.Newobj, Member.ctor typeof<Func<Task<obj>>> [| typeof<obj>; typeof<nativeint> |])
        m.Emit(OpCodes.Call, Member.method' typeof<Runtime> "Run")
        m.Emit OpCodes.Ret

        let initializer = shapesType.DefineTypeInitializer()
        let s = initializer.GetILGenerator()
        for pair in shapes do
            let struct (id, shapeName, positions, labels) = pair.Key
            ldint s id
            s.Emit(OpCodes.Ldstr, shapeName)
            ldint s positions
            s.Emit(OpCodes.Ldstr, labels)
            s.Emit(OpCodes.Call, Member.method' typeof<Shape> "Get")
            s.Emit(OpCodes.Stsfld, pair.Value)
        // The plans refer to shapes, which are made above.
        for pair in plans do
            let struct (shapeField, names, optional, further) = pair.Key
            s.Emit(OpCodes.Ldsfld, shapeField)
            s.Emit(OpCodes.Ldstr, names)
            s.Emit(OpCodes.Ldstr, optional)
            ldint s further
            s.Emit(
                OpCodes.Newobj,
                Member.ctor typeof<Parameters> [| typeof<Shape>; typeof<string>; typeof<string>; typeof<int> |])
            s.Emit(OpCodes.Stsfld, pair.Value)
        for pair in empties do
            s.Emit(OpCodes.Ldsfld, pair.Key)
            s.Emit(OpCodes.Ldc_I4_0)
            s.Emit(OpCodes.Newarr, typeof<obj>)
            s.Emit(OpCodes.Newobj, Member.ctor typeof<SetValue> [| typeof<Shape>; typeof<obj[]> |])
            s.Emit(OpCodes.Stsfld, pair.Value)
        if notes.IsValueCreated then
            let places = x.Noted
            s.Emit(OpCodes.Ldstr, String.Join("\n", [| for p in places -> $"{Option.get covered[p.File]}\t{p.Line}" |]))
            s.Emit(OpCodes.Ldstr, String [| for p in places -> if reached.Contains p then '1' else '0' |])
            s.Emit(OpCodes.Call, Member.method' typeof<Coverage> "Start")
            s.Emit(OpCodes.Stsfld, notes.Value)
        s.Emit OpCodes.Ret

        // What the C# compiler states for each configuration. Optimized code loses the places of most calls, so the
        // JIT optimizes i code only in a release build.
        let modes =
            if optimize then DebuggableAttribute.DebuggingModes.IgnoreSymbolStoreSequencePoints
            else
                DebuggableAttribute.DebuggingModes.Default
                ||| DebuggableAttribute.DebuggingModes.DisableOptimizations
        let debuggable = Member.ctor typeof<DebuggableAttribute> [| typeof<DebuggableAttribute.DebuggingModes> |]
        assembly.SetCustomAttribute(CustomAttributeBuilder(debuggable, [| box modes |]))

        shapesType.CreateType() |> ignore
        testsType.CreateType() |> ignore
        globalsType.CreateType() |> ignore
        for t in types do t.CreateType() |> ignore
        programType.CreateType() |> ignore

        let metadata, ilStream, data, symbols = assembly.GenerateMetadata()
        let entryPoint = MetadataTokens.MethodDefinitionHandle main.MetadataToken
        let pdb = BlobBuilder()
        let pdbBuilder = PortablePdbBuilder(symbols, metadata.GetRowCounts(), entryPoint)
        let id = pdbBuilder.Serialize pdb
        let debug = DebugDirectoryBuilder()
        debug.AddCodeViewEntry(name + ".pdb", id, pdbBuilder.FormatVersion)
        debug.AddEmbeddedPortablePdbEntry(pdb, pdbBuilder.FormatVersion)
        let header = PEHeaderBuilder(imageCharacteristics = Characteristics.ExecutableImage)
        let pe =
            ManagedPEBuilder(
                header,
                MetadataRootBuilder metadata,
                ilStream,
                mappedFieldData = data,
                debugDirectoryBuilder = debug,
                entryPoint = entryPoint)
        let blob = BlobBuilder()
        pe.Serialize blob |> ignore
        blob.ToArray()

/// Generates an assembly whose '$Program.Run' method returns the value of the root expression. 'sources' are the
/// paths of the source files, by their numbers in positions, or nothing for a file that stack traces leave out.
/// Without 'optimize', the JIT keeps the source places. 'covered' names the files, by the same numbers, of whose
/// statements the program notes that they have run, in the field 'Notes' of '$Shapes', and 'reached' are those that have run
/// before it starts. The second result is the statement of each note.
let assembly
    (name: string)
    (facts: Facts)
    (algebra: Algebra)
    (wellKnown: IReadOnlyDictionary<Def, int>)
    (sources: string option list)
    (optimize: bool)
    (covered: string option list)
    (reached: Set<Pos>)
    (root: Expr)
    : byte[] * Pos[] =
    let predefined : (string * Predefinition * (ILGenerator -> unit)) list =
        let constructor (name: string) (elements: int) =
            "%" + name.Substring 1, Constructs(Numbers[name], name, elements), ignore<ILGenerator>
        [ "panic", Primitive Panics, fun il -> il.Emit(OpCodes.Call, Member.method' typeof<Runtime> "Panic")
          constructor "#True" 0
          constructor "#False" 0
          constructor "#Syntax" 3
          constructor "#Foreign" 0
          "%array", Primitive Positions,
          fun il -> il.Emit(OpCodes.Call, Member.getter typeof<Operations> "ArrayOfPositions") ]
    // The first pass finds which functions can wait. Only those are compiled so that they can, which costs speed.
    let survey = Emitter(name, facts, algebra, wellKnown, sources, optimize, covered, reached, None)
    survey.Walk(root, predefined) |> ignore
    let emitter = Emitter(name, facts, algebra, wellKnown, sources, optimize, covered, reached, Some(survey.Waiting()))
    emitter.Image(emitter.Walk(root, predefined)), emitter.Noted
