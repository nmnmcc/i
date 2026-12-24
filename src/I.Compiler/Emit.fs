// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

/// Generates IL. Types are erased: every i value is an object, and services are passed as one hidden argument.
///
/// A function value is an instance of a class that derives from 'Function'. When every branch of a definition takes
/// the same number of positional arguments, the class also has a method with one parameter for each argument, and a
/// call that names the definition uses that method directly.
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
    /// A method of a definition. The method of a closure needs the closure, which is the value of the name.
    | Method of arity: int * method': MethodBuilder * closure: TypeBuilder option * parameters: I.Compiler.Parameter list
    /// A method of a region with a 'params' array: the fixed arguments, and then the others as one array.
    | Params of fixedCount: int * method': MethodBuilder * closure: TypeBuilder option
    | Construct of shape: FieldBuilder * arity: int

type private Binding = { Loc: Loc; Known: Known option }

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
      Frame: Frame option }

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

type private Emitter
    (name: string, facts: Facts, algebra: Algebra, wellKnown: IReadOnlyDictionary<Def, int>, sources: string option list, optimize: bool) =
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
    /// How the set patterns that take names or have defaults take a set.
    let plans = Dictionary<struct (FieldBuilder * string * string * int), FieldBuilder>()
    /// A set without elements is immutable, so there is one value of each such shape.
    let empties = Dictionary<FieldBuilder, FieldBuilder>(HashIdentity.Reference)
    let tests = Dictionary<struct (Ty * Ty), MethodBuilder>()
    let mutable classes = 0
    let mutable globals = 0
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

    let constructorId (d: Def option) =
        match d with
        | None -> 0
        | Some d ->
            match wellKnown.TryGetValue d with
            | true, id -> id
            | _ -> d.Id + 100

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
                il.MarkSequencePoint(document, pos.Line, pos.Column, pos.Line, pos.Column + 1)
        | None -> ()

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

    /// The members of a type that have one run-time representation. Plain sets with the labels of a variadic type are
    /// one kind, whatever their numbers of positions.
    let kind (variadic: Set<string list>) (m: Ty) =
        let rest keys = "rest " + String.Join(",", labelsOf keys)
        match m with
        | Variadic(keys, _, _) -> rest keys
        | Con(None, keys, _) when variadic.Contains(labelsOf keys) -> rest keys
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
            let members = algebra.Members t |> List.filter (algebra.IsEmpty >> not)
            let target =
                algebra.Members u
                |> List.filter (algebra.IsEmpty >> not)
                // A .NET type can hold values of other representations, so it is tried first.
                |> List.sortBy (function Foreign _ -> 0 | _ -> 1)
            // Nothing is known about a value of type 'Any', or of a type parameter that is narrowed to a testable type.
            let unknown =
                members |> List.contains Top
                || (algebra.IsTestable u && members |> List.exists (function TVar _ -> true | _ -> false))
            // Such a value is looked for in each representation of u.
            let source =
                if not unknown then members
                else
                    [ for m in target do
                          match m with
                          | ArrayOf _ -> yield ArrayOf Top
                          | Con(None, keys, _) -> yield Con(None, keys, [ for _ in keys -> Top ])
                          | Variadic(keys, _, _) -> yield Variadic(keys, [ for _ in keys -> Top ], Top)
                          | Con(Some d, keys, _) -> yield Con(Some d, keys, snd (algebra.Widest d))
                          | Atom _
                          | Foreign _ -> yield m
                          | Constant value -> yield Atom(baseOf value)
                          | _ -> () ]
                    |> List.distinct
            // Where u is not testable, the checker requires that a value of a type parameter belongs to it.
            if unknown && target |> List.contains Top then answer true
            elif source |> List.exists (function TVar _ -> true | _ -> false) then answer true
            else
                let variadic =
                    set [ for m in source @ target do
                              match m with
                              | Variadic(keys, _, _) -> yield labelsOf keys
                              | _ -> () ]
                for group in source |> List.groupBy (kind variadic) |> List.map snd do
                    let isRest = (kind variadic group.Head).StartsWith("rest ", StringComparison.Ordinal)
                    let labels = match group.Head with Con(_, keys, _) | Variadic(keys, _, _) -> labelsOf keys | _ -> []
                    // Emits a test that the value is a plain set with these labels and positions.
                    let isSet (positions: int) (exact: bool) =
                        ldint il positions
                        il.Emit(OpCodes.Ldstr, String.Join("\n", labels))
                        ldint il (if exact then 1 else 0)
                        il.Emit(OpCodes.Call, op "IsSet")
                    let next = il.DefineLabel()
                    let all = group |> List.forall (fun g -> algebra.Fits(g, u))
                    let none = not (group |> List.exists (fun g -> algebra.Meets(g, u)))
                    il.Emit OpCodes.Ldarg_0
                    let isinst (clr: Type) =
                        il.Emit(OpCodes.Isinst, clr)
                        il.Emit(OpCodes.Brfalse, next)
                    match group.Head with
                    | _ when isRest ->
                        isSet 0 false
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
                    | Variadic _ | Top | TVar _ | App _ | Union _ | Row _ -> failwith "Unexpected member."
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
                    elif isRest then
                        // The value is in u if it is in one of the plain set types with these labels.
                        let column (key: Key) = algebra.UnionOf [ for g in group -> typeAt key g ]
                        let further (first: int) = algebra.UnionOf(group |> List.collect (positionsFrom first))
                        for member' in target do
                            let candidate =
                                match member' with
                                | Con(None, keys, parts) when labelsOf keys = labels -> Some(keys, parts, None)
                                | Variadic(keys, parts, element) when labelsOf keys = labels -> Some(keys, parts, Some element)
                                | _ -> None
                            match candidate with
                            | None -> ()
                            | Some(keys, parts, element) ->
                                let otherwise = il.DefineLabel()
                                il.Emit OpCodes.Ldarg_0
                                isSet (positionCount keys) element.IsNone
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
                                    il.Emit(OpCodes.Call, test (column k) part)
                                    il.Emit(OpCodes.Brfalse, otherwise)
                                element
                                |> Option.iter (fun element ->
                                    let first = positionCount keys
                                    il.Emit OpCodes.Ldarg_0
                                    ldint il first
                                    il.Emit(OpCodes.Call, op "Rest")
                                    il.Emit OpCodes.Ldnull
                                    il.Emit(OpCodes.Ldftn, test (further first) element)
                                    il.Emit(OpCodes.Newobj, Member.ctor typeof<Func<obj, bool>> [| typeof<obj>; typeof<nativeint> |])
                                    il.Emit(OpCodes.Call, op "All")
                                    il.Emit(OpCodes.Brfalse, otherwise))
                                answer true
                                il.MarkLabel otherwise
                        answer false
                    else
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
        | Fields(d, subs, more, rest) ->
            let keys = List.map fst subs
            let labels = keys |> List.choose (function KLab l -> Some l | _ -> None) |> String.concat "\n"
            // A set that does not have the keys of the pattern can still give them by name, or leave them to defaults.
            let taken =
                if p.Parameters.IsEmpty then None
                else
                    let optional = set [ for q in p.Parameters do if q.Optional then q.Key ]
                    let further = if more then 2 elif rest.IsSome then 1 else 0
                    Some(plan d keys p.Parameters optional further)
            let value, arranged =
                match taken with
                | Some _ ->
                    let slot = il.DeclareLocal typeof<obj>
                    load ctx value
                    il.Emit(OpCodes.Stloc, slot)
                    Local slot, il.DefineLabel()
                | None -> value, fail
            // Where to go if the set does not have the keys of the pattern.
            let other = if taken.IsSome then il.DefineLabel() else fail
            match taken with
            // '..' ignores other keys, which can be names of positions, so the set is always arranged.
            | Some _ when more -> il.Emit(OpCodes.Br, other)
            | _ when rest.IsSome && not more ->
                load ctx value
                ldint il (positionCount keys)
                il.Emit(OpCodes.Ldstr, labels)
                ldint il 0
                il.Emit(OpCodes.Call, op "IsSet")
                il.Emit(OpCodes.Brfalse, other)
            | _ when more ->
                load ctx value
                ldint il (constructorId d)
                ldint il (positionCount keys)
                il.Emit(OpCodes.Ldstr, labels)
                il.Emit(OpCodes.Call, op "HasKeys")
                il.Emit(OpCodes.Brfalse, other)
            | _ ->
                load ctx value
                il.Emit(OpCodes.Isinst, typeof<SetValue>)
                il.Emit(OpCodes.Brfalse, other)
                load ctx value
                castSet il
                il.Emit(OpCodes.Callvirt, Member.getter typeof<SetValue> "Shape")
                il.Emit(OpCodes.Ldsfld, shape d keys)
                il.Emit(OpCodes.Bne_Un, other)
            match taken with
            | Some field ->
                il.Emit(OpCodes.Br, arranged)
                il.MarkLabel other
                il.Emit(OpCodes.Ldsfld, field)
                load ctx value
                il.Emit(OpCodes.Callvirt, Member.method' typeof<Parameters> "Arrange")
                save ctx value
                load ctx value
                il.Emit(OpCodes.Brfalse, fail)
                il.MarkLabel arranged
            | None -> ()
            let element (ctx: Ctx) (k: Key) =
                load ctx value
                match k with
                | KPos i ->
                    ldint il i
                    il.Emit(OpCodes.Call, op "Position")
                | KLab l ->
                    il.Emit(OpCodes.Ldstr, l)
                    il.Emit(OpCodes.Call, op "Label")
                store ctx typeof<obj>
            let ctx =
                subs |> List.fold (fun ctx (k, q) ->
                    match q.Default, q.Shape with
                    | None, Wildcard -> ctx
                    | None, _ -> matchPattern ctx q (element ctx k) fail defaults
                    | Some value, _ -> matchDefaulted ctx q (element ctx k) value fail defaults) ctx
            match rest with
            | None
            | Some { Shape = Wildcard } -> ctx
            | Some rest ->
                load ctx value
                ldint il (positionCount keys)
                il.Emit(OpCodes.Call, op "Rest")
                let elements = store ctx typeof<obj>
                let bind (n: string) = { ctx with Locals = ctx.Locals.Add(n, { Loc = elements; Known = None }) }
                match rest.Shape with
                | Name n -> bind n
                | Annotated(n, u) ->
                    // Each element is tested, unless all values that reach the pattern have the type.
                    let reaching = algebra.UnionOf(List.ofSeq facts.Domains[rest.Source])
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
                | _ -> failwith "The pattern of the further elements is not a name."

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
            | Fields(None, subs, false, None) when subs |> List.forall (fun (k, _) -> match k with KPos _ -> true | _ -> false) ->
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
            if shell.Variadic then Params(arity - 1, method', closure)
            else Method(arity, method', closure, parametersOf shell.Source arity))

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
            arrange parameters wanted false false (List.sort keys)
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
            value services
            castSet il
            il.Emit(OpCodes.Call, Member.method' typeof<Services> "Provide")
            let provided = store ctx typeof<Services>
            x.Emit({ ctx with Services = provided }, tail, body)
        | Block(statements, last) ->
            let inner = x.EmitLocals(ctx, statements)
            mark inner (Ast.exprPos last)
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
            mark ctx pos
            il.Emit(OpCodes.Call, op operators[o])
            finish ()
        | Call(Expr(_, Fn([], branches)), argument) -> x.EmitMatch(ctx, tail, branches, argument)
        | Call(f, argument) -> x.EmitCall(ctx, tail, pos, f, argument)
        | External _ ->
            let shell = x.Declare(ctx, None, false, e)
            x.Define(ctx, shell)
            x.Instantiate(ctx, shell)
            finish ()
        | Bind(method', functions) ->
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
        let call (opcode: OpCode) (method': MethodInfo) =
            mark ctx pos
            if tail then il.Emit OpCodes.Tailcall
            il.Emit(opcode, method')
            // A place where the JIT can relate the return address to the statement of the call, for stack traces.
            if not tail then il.Emit OpCodes.Nop
            finish ()
        /// Calls the method that takes the arguments separately. 'push' loads them.
        let direct (binding: Binding) (arity: int) (method': MethodBuilder) (closure: TypeBuilder option) (push: unit -> unit) =
            match ctx.Frame with
            // A tail call of a function to itself assigns the parameters and jumps, so it is a loop.
            | Some frame when tail && obj.ReferenceEquals(frame.Method, method') ->
                push ()
                load ctx ctx.Services
                for i in arity .. -1 .. 0 do il.Emit(OpCodes.Starg, int16 (frame.First + i))
                il.Emit(OpCodes.Br, frame.Start)
            | _ ->
                closure |> Option.iter (fun t ->
                    load ctx binding.Loc
                    il.Emit(OpCodes.Castclass, t))
                push ()
                load ctx ctx.Services
                call OpCodes.Call method'
        let placed =
            match target, arguments with
            | Some { Known = Some(Method(arity, _, _, _)) }, Some arguments when arguments.Length = arity -> None
            | Some { Known = Some(Method(arity, _, _, parameters)) }, _ -> placement parameters arity items
            | _ -> None
        match target, arguments with
        | Some({ Known = Some(Method(arity, method', closure, _)) } as binding), Some arguments when arguments.Length = arity ->
            direct binding arity method' closure (fun () -> Array.iter value arguments)
        | Some({ Known = Some(Method(arity, method', closure, _)) } as binding), _ when placed.IsSome ->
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
            direct binding arity method' closure (fun () ->
                for slot in slots do
                    match slot with
                    | Some slot -> load ctx slot
                    | None -> il.Emit OpCodes.Ldnull)
        | Some({ Known = Some(Params(fixedCount, method', closure)) } as binding), Some arguments when arguments.Length >= fixedCount ->
            closure |> Option.iter (fun t ->
                load ctx binding.Loc
                il.Emit(OpCodes.Castclass, t))
            Array.iter value (Array.truncate fixedCount arguments)
            newObjectArray ctx (arguments.Length - fixedCount) (fun i -> value arguments[fixedCount + i])
            load ctx ctx.Services
            call OpCodes.Call method'
        | Some { Known = Some(Construct(shapeField, arity)) }, _ when (items |> List.forall (function Spread _ -> false | _ -> true)) && items.Length = arity ->
            x.EmitSet(ctx, Some shapeField, items)
            finish ()
        | _ ->
            value f
            il.Emit(OpCodes.Castclass, typeof<Function>)
            match arguments with
            | Some arguments when arguments.Length < applies.Length ->
                Array.iter value arguments
                load ctx ctx.Services
                call OpCodes.Callvirt (Member.method' typeof<Function> applies[arguments.Length])
            | _ ->
                value argument
                castSet il
                load ctx ctx.Services
                call OpCodes.Callvirt (Member.method' typeof<Function> "Invoke")

    /// Creates a set. A constructor gives its own shape.
    member private x.EmitSet(ctx: Ctx, constructor: FieldBuilder option, items: Item list) =
        let il = ctx.IL
        let value inner = x.Emit(ctx, false, inner)
        let shapeOr (keys: unit -> Key list) = match constructor with Some s -> s | None -> shape None (keys ())
        if items.IsEmpty && constructor.IsNone then il.Emit(OpCodes.Call, Member.getter typeof<Operations> "Unit")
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
            | Fields(_, subs, _, _) ->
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
        let direct =
            arity
            |> Option.map (fun arity ->
                let parameters = Array.append (Array.create arity typeof<obj>) [| typeof<Services> |]
                let attributes = if isStatic then publicStatic else MethodAttributes.Public ||| MethodAttributes.HideBySig
                arity, t.DefineMethod(shown, attributes, typeof<obj>, parameters))
        let invoke = t.DefineMethod("Invoke", publicVirtual, typeof<obj>, [| typeof<SetValue>; typeof<Services> |])
        t.DefineMethodOverride(invoke, Member.method' typeof<Function> "Invoke")
        { Class = t
          Constructor = constructor
          Name = name
          Captured = captured
          Static = isStatic
          Direct = direct
          Variadic = variadic
          Invoke = invoke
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
        il.Emit OpCodes.Tailcall
        il.Emit(OpCodes.Call, direct)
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
            il.Emit OpCodes.Tailcall
            il.Emit(OpCodes.Call, direct)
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
            let apply = shell.Class.DefineMethod(applies[arity], publicVirtual, typeof<obj>, parameters)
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
        let body (method': MethodBuilder) (first: int) (services: int) (selfCalls: bool) =
            let il = method'.GetILGenerator()
            // A recursion that is too deep must end with an error that names the place.
            il.Emit(OpCodes.Call, Member.method' typeof<RuntimeHelpers> "EnsureSufficientExecutionStack")
            let start = il.DefineLabel()
            il.MarkLabel start
            { IL = il
              Globals = ctx.Globals
              Locals = captured
              Services = Argument services
              Frame = if selfCalls then Some { Method = method'; Start = start; First = first } else None }
        match shell.Direct with
        | Some(arity, direct) ->
            if shell.Variadic then x.Collect(shell, arity, direct) else x.Forward(shell, arity, direct)
            let first = if shell.Static then 0 else 1
            let inner = body direct first (first + arity) true
            match shell.Source with
            | Expr(_, Fn(_, branches)) ->
                // Name the parameters after the first branch, for debuggers.
                match facts.Patterns[branches.Head.Pat].Shape with
                | Fields(_, subs, _, _) ->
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
                let inner = body shell.Invoke 1 2 false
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
            let d, _ = facts.Records[service]
            load ctx ctx.Services
            ldint il (constructorId (Some d))
            il.Emit(OpCodes.Call, Member.method' typeof<Services> "Find")
            x.ToClr(il, Interop.MRecord service, None)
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
                x.Emit(ctx, false, e)
                il.Emit OpCodes.Pop
            | Let(_, pattern, body) when not (isDefinition statement) ->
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
        for n, shell in shells do
            x.Define(ctx, shell)
            x.Instantiate(ctx, shell)
            save ctx targets[n]
        for statement in statements do
            match statement with
            | Do(pos, e) ->
                mark ctx pos
                x.Emit(ctx, false, e)
                il.Emit OpCodes.Pop
            | Let(_, pattern, body) when not (isDefinition statement) -> x.EmitBinding(ctx, pattern, body, targets)
            | _ -> ()
        ctx

    // ---- .NET [6.4] ----

    /// Converts the i value on the stack. 'services' pushes the services that a converted function runs with.
    member private x.ToClr(il: ILGenerator, marshal: Interop.Marshal, services: (unit -> unit) option) =
        match marshal with
        | Interop.MInt -> il.Emit(OpCodes.Unbox_Any, typeof<int64>)
        | Interop.MFloat -> il.Emit(OpCodes.Unbox_Any, typeof<double>)
        | Interop.MString -> il.Emit(OpCodes.Castclass, typeof<string>)
        | Interop.MBoolean -> il.Emit(OpCodes.Call, op "IsTrue")
        | Interop.MUnit -> il.Emit OpCodes.Pop
        | Interop.MBytes ->
            il.Emit(OpCodes.Ldtoken, typeof<byte[]>)
            il.Emit(OpCodes.Call, Member.method' typeof<Type> "GetTypeFromHandle")
            il.Emit(OpCodes.Call, Member.method' typeof<Conversions> "ToClr")
            il.Emit(OpCodes.Castclass, typeof<byte[]>)
        | Interop.MArray(_, element) ->
            let target = element.MakeArrayType()
            il.Emit(OpCodes.Ldtoken, target)
            il.Emit(OpCodes.Call, Member.method' typeof<Type> "GetTypeFromHandle")
            il.Emit(OpCodes.Call, Member.method' typeof<Conversions> "ToClr")
            il.Emit(OpCodes.Castclass, target)
        | Interop.MRecord clr ->
            let _, fields = facts.Records[clr]
            il.Emit(OpCodes.Castclass, typeof<SetValue>)
            let data = il.DeclareLocal typeof<SetValue>
            il.Emit(OpCodes.Stloc, data)
            let constructor = nonNull (Array.exactlyOne (clr.GetConstructors()))
            for parameter in constructor.GetParameters() do
                let index = fields |> List.findIndex (fun (_, field, _, _) -> field.Name = string parameter.Name)
                let _, _, toClr, _ = fields[index]
                il.Emit(OpCodes.Ldloc, data)
                il.Emit(OpCodes.Callvirt, Member.getter typeof<SetValue> "Fields")
                ldint il index
                il.Emit OpCodes.Ldelem_Ref
                x.ToClr(il, toClr, services)
            il.Emit(OpCodes.Newobj, constructor)
        | Interop.MFunction(delegateType, parameters, result, needs) ->
            // A class that holds the i function. Its method is the target of the delegate.
            let t = newClass "Callback" typeof<obj>
            let target = t.DefineField("function", typeof<Function>, FieldAttributes.Public)
            let captured = t.DefineField("services", typeof<Services>, FieldAttributes.Public)
            let constructor = t.DefineDefaultConstructor MethodAttributes.Public
            let invoke = nonNull (delegateType.GetMethod "Invoke")
            let types = [| for p in invoke.GetParameters() -> p.ParameterType |]
            let method' = t.DefineMethod("Invoke", MethodAttributes.Public ||| MethodAttributes.HideBySig, invoke.ReturnType, types)
            let body = method'.GetILGenerator()
            body.Emit OpCodes.Ldarg_0
            body.Emit(OpCodes.Ldfld, target)
            let inner = { IL = body; Globals = Map.empty; Locals = Map.empty; Services = Argument 0; Frame = None }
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
            if needs > 0 then
                newSet inner (shape None [ for i in 0 .. needs - 1 -> KPos i ]) needs (fun i -> argument (arguments + i))
                body.Emit(OpCodes.Call, Member.method' typeof<Services> "Provide")
            body.Emit(OpCodes.Callvirt, Member.method' typeof<Function> (if direct then applies[arguments] else "Invoke"))
            x.ToClr(body, result, None)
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
        | Interop.MObject t ->
            if t.IsValueType then il.Emit(OpCodes.Unbox_Any, t)
            elif t <> typeof<obj> then il.Emit(OpCodes.Castclass, t)
        | Interop.MOpaque t ->
            if t <> typeof<obj> then il.Emit(OpCodes.Castclass, t)

    member private x.FromClr(il: ILGenerator, marshal: Interop.Marshal, clr: Type) =
        match marshal with
        | Interop.MRecord _ ->
            let d, fields = facts.Records[clr]
            let record = il.DeclareLocal clr
            il.Emit(OpCodes.Stloc, record)
            let keys = [ for key, _, _, _ in fields -> key ]
            let inner = { IL = il; Globals = Map.empty; Locals = Map.empty; Services = Argument 0; Frame = None }
            newSet inner (shape (Some d) keys) fields.Length (fun i ->
                let _, field, _, fromClr = fields[i]
                il.Emit(OpCodes.Ldloc, record)
                il.Emit(OpCodes.Ldfld, field)
                x.FromClr(il, fromClr, field.FieldType))
        | Interop.MUnit -> il.Emit(OpCodes.Call, Member.getter typeof<Operations> "Unit")
        | Interop.MCallable(delegateType, parameters, result) ->
            // A class that holds the delegate. Its method takes i values, converts them, and calls the delegate.
            let t = newClass "Adapter" typeof<obj>
            let target = t.DefineField("target", delegateType, FieldAttributes.Public)
            let constructor = t.DefineDefaultConstructor MethodAttributes.Public
            let objects = Array.create parameters.Length typeof<obj>
            let method' = t.DefineMethod("Invoke", MethodAttributes.Public ||| MethodAttributes.HideBySig, typeof<obj>, objects)
            let invoke = nonNull (delegateType.GetMethod "Invoke")
            let body = method'.GetILGenerator()
            body.Emit OpCodes.Ldarg_0
            body.Emit(OpCodes.Ldfld, target)
            parameters
            |> List.iteri (fun i parameter ->
                body.Emit(OpCodes.Ldarg, int16 (i + 1))
                x.ToClr(body, parameter, None))
            body.Emit(OpCodes.Callvirt, invoke)
            x.FromClr(body, result, invoke.ReturnType)
            body.Emit OpCodes.Ret
            il.Emit(OpCodes.Castclass, delegateType)
            let value = il.DeclareLocal delegateType
            il.Emit(OpCodes.Stloc, value)
            il.Emit(OpCodes.Newobj, constructor)
            il.Emit OpCodes.Dup
            il.Emit(OpCodes.Ldloc, value)
            il.Emit(OpCodes.Stfld, target)
            il.Emit(OpCodes.Ldftn, method')
            let adapted = Linq.Expressions.Expression.GetFuncType(Array.create (parameters.Length + 1) typeof<obj>)
            il.Emit(OpCodes.Newobj, nonNull (adapted.GetConstructor [| typeof<obj>; typeof<nativeint> |]))
            il.Emit(OpCodes.Call, Member.method' typeof<Conversions> "FromClr")
        | Interop.MOpaque _ -> il.Emit(OpCodes.Call, Member.method' typeof<Conversions> "Opaque")
        | _ ->
            if clr.IsValueType then il.Emit(OpCodes.Box, clr)
            il.Emit(OpCodes.Call, Member.method' typeof<Conversions> "FromClr")

    /// Emits the program. The expression is the body of the static method '$Program.Run'.
    member x.Build(root: Expr, predefined: (string * (ILGenerator -> unit)) list) : byte[] =
        let run = programType.DefineMethod("Run", publicStatic, typeof<obj>, Type.EmptyTypes)
        let il = run.GetILGenerator()
        il.Emit OpCodes.Ldnull
        let services = il.DeclareLocal typeof<Services>
        il.Emit(OpCodes.Stloc, services)
        let mutable ctx = { IL = il; Globals = Map.empty; Locals = Map.empty; Services = Local services; Frame = None }
        for n, value in predefined do
            let field = newGlobal n
            value il
            il.Emit(OpCodes.Stsfld, field)
            ctx <- { ctx with Globals = ctx.Globals.Add(n, { Loc = Global field; Known = None }) }
        // The blocks that enclose the program are evaluated once, so their names are global.
        let rec enter (ctx: Ctx) (e: Expr) =
            match e with
            | Expr(_, Block(statements, last)) -> enter (x.EmitGlobals(ctx, statements)) last
            | _ ->
                mark ctx (Ast.exprPos e)
                x.Emit(ctx, false, e)
        enter ctx root
        il.Emit OpCodes.Ret

        let main = programType.DefineMethod("Main", publicStatic, typeof<int>, [| typeof<string[]> |])
        let m = main.GetILGenerator()
        m.Emit OpCodes.Ldnull
        m.Emit(OpCodes.Ldftn, run)
        m.Emit(OpCodes.Newobj, Member.ctor typeof<Func<obj>> [| typeof<obj>; typeof<nativeint> |])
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
/// Without 'optimize', the JIT keeps the source places.
let assembly
    (name: string)
    (facts: Facts)
    (algebra: Algebra)
    (wellKnown: IReadOnlyDictionary<Def, int>)
    (sources: string option list)
    (optimize: bool)
    (root: Expr)
    : byte[] =
    let predefined : (string * (ILGenerator -> unit)) list =
        let constructor (id: int) (typeName: string) (positions: int) (il: ILGenerator) =
            il.Emit(OpCodes.Ldc_I4, id)
            il.Emit(OpCodes.Ldstr, typeName)
            il.Emit(OpCodes.Ldc_I4, positions)
            il.Emit(OpCodes.Ldstr, "")
            il.Emit(OpCodes.Call, Member.method' typeof<Shape> "Get")
            il.Emit(OpCodes.Call, op "Constructor")
        [ "panic", fun il -> il.Emit(OpCodes.Call, Member.method' typeof<Runtime> "Panic")
          "%True", constructor 1 "#True" 0
          "%False", constructor 2 "#False" 0
          "%Syntax", constructor 3 "#Syntax" 3
          "%array", fun il -> il.Emit(OpCodes.Call, Member.getter typeof<Operations> "ArrayOfPositions") ]
    Emitter(name, facts, algebra, wellKnown, sources, optimize).Build(root, predefined)
