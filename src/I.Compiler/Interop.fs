// SPDX-License-Identifier: GPL-3.0-or-later

/// Section 6 of SPEC.md: how i types and .NET types correspond, at the boundary of a foreign region.
module I.Compiler.Interop

open System
open System.Collections.Generic
open System.Collections.Immutable
open System.IO
open System.Reflection
open System.Runtime.CompilerServices
open System.Threading.Tasks
open FSharp.Reflection

/// How a value crosses between i and .NET.
type Marshal =
    /// Int to or from Int64.
    | MInt
    /// Float to or from Double.
    | MFloat
    | MString
    | MBoolean
    | MUnit
    /// An array, whose elements cross as 'element'. An 'ImmutableArray' shares the elements with i, because neither side
    /// can change them. A 'T[]' can change, so each side has its own.
    | MArray of element: Marshal * item: Type * isShared: bool
    /// 'Bytes' to or from 'byte[]', which is copied.
    | MBytes
    | MObject of Type
    /// An i function as a delegate, which .NET code calls.
    /// The last 'needs' parameters of the delegate are services.
    | MFunction of delegate': Type * parameters: Marshal list * result: Marshal * needs: int
    /// A delegate that .NET code passes to i and that takes delegates. The compiler writes the code that calls it,
    /// because converting an i function to a delegate at run time would need reflection.
    | MCallable of delegate': Type * parameters: Marshal list * result: Marshal
    /// A nominal type or a union, as the .NET type that stands for it. A type parameter of a method stays one here, because
    /// it says what crosses unchanged.
    | MStruct of Type
    /// A value of a type parameter, which crosses unchanged.
    | MOpaque
    /// A .NET task, or value task, whose result crosses as 'result'. i waits for it, without a thread.
    | MTask of taskType: Type * result: Marshal

/// The type of the result of a task or value task, which is 'Void' for one without a result, or None for another type.
let awaited (clr: Type) : Type option =
    if clr = typeof<Task> || clr = typeof<ValueTask> then Some typeof<Void>
    elif clr.IsGenericType then
        let definition = clr.GetGenericTypeDefinition()
        if definition = typedefof<Task<obj>> || definition = typedefof<ValueTask<obj>> then
            Some(clr.GetGenericArguments()[0])
        else None
    else None

/// The type of the elements of a .NET type that stands for an array, and whether it shares them with i.
let itemOf (clr: Type) : (Type * bool) option =
    if clr.IsSZArray then Some(nonNull (clr.GetElementType()), false)
    elif clr.IsGenericType && clr.GetGenericTypeDefinition() = typedefof<ImmutableArray<_>> then
        Some(clr.GetGenericArguments()[0], true)
    else None

/// The constructors of a .NET union, each of which takes one of its cases, or none for another type [6.4].
let casesOf (clr: Type) : ConstructorInfo list =
    // A union can have its members in an interface instead, which no 'union' of C# does.
    if clr.IsDefined(typeof<UnionAttribute>, false) && isNull (clr.GetNestedType "IUnionMembers") then
        [ for constructor in clr.GetConstructors() do
              if constructor.GetParameters().Length = 1 then yield constructor ]
    else []

/// The generic types of the tuples of .NET that are structs, by the number of their elements. A longer one nests them.
let private tuples =
    [| typeof<ValueTuple>
       typedefof<ValueTuple<_>>
       typedefof<ValueTuple<_, _>>
       typedefof<ValueTuple<_, _, _>>
       typedefof<ValueTuple<_, _, _, _>>
       typedefof<ValueTuple<_, _, _, _, _>>
       typedefof<ValueTuple<_, _, _, _, _, _>>
       typedefof<ValueTuple<_, _, _, _, _, _, _>> |]

/// The type of the tuples with a number of elements, if there is one.
let tupleOf (count: int) : Type option = Array.tryItem count tuples

/// The types of the elements of a tuple, or None for another type. An F# region makes tuples that are classes.
let elementsOf (clr: Type) : Type list option =
    let definition = if clr.IsGenericType then clr.GetGenericTypeDefinition() else clr
    let elements = List.ofArray (clr.GetGenericArguments())
    let isClass = definition.Namespace = "System" && definition.Name.StartsWith("Tuple`", StringComparison.Ordinal)
    if Array.contains definition tuples || isClass && elements.Length < tuples.Length then Some elements else None

/// The cases of an F# union, or none for another type. The lists of F# are no unions of i.
let namedCases (clr: Type) : UnionCaseInfo list =
    if FSharpType.IsUnion clr && clr.Namespace <> typeof<list<int>>.Namespace then List.ofArray (FSharpType.GetUnionCases clr)
    else []

/// The .NET type that crosses. A generic method has one instance, where each type parameter is 'Object', because every
/// value of i is an object.
let rec erased (clr: Type) : Type =
    if not clr.ContainsGenericParameters then clr
    elif clr.IsGenericParameter then typeof<obj>
    elif clr.IsArray then (erased (nonNull (clr.GetElementType()))).MakeArrayType()
    else clr.GetGenericTypeDefinition().MakeGenericType(Array.map erased (clr.GetGenericArguments()))

/// A static method of a foreign region.
type Method =
    { Method: MethodInfo
      Parameters: Marshal list
      Result: Marshal
      /// The structs of the services that the method receives after its arguments [6.4].
      Services: Type list
      /// The last parameter is a 'params' array, which receives the further positions of the argument.
      Variadic: bool }

/// The assemblies that the program references in addition to .NET.
let private references = List<Assembly>()
let private paths = List<string>()

/// The paths of the referenced assemblies.
let referencePaths () = lock references (fun () -> List.ofSeq paths)

/// The builds of the referenced assemblies, in an order that does not depend on their paths.
let referenceIdentities () : string list =
    lock references (fun () -> [ for a in references -> string a.ManifestModule.ModuleVersionId ] |> List.sort)

/// Adds an assembly, if it is not one of them already: a process can compile a program again and again.
let addReference (path: string) =
    let path = Path.GetFullPath path
    lock references (fun () ->
        if not (paths.Contains path) then
            references.Add(Assembly.LoadFrom path)
            paths.Add path)

let private platform =
    lazy
        match AppContext.GetData "TRUSTED_PLATFORM_ASSEMBLIES" with
        | :? string as list ->
            list.Split Path.PathSeparator
            |> Array.map (fun path -> string (Path.GetFileNameWithoutExtension path))
            |> Array.filter (fun n -> n.StartsWith("System", StringComparison.Ordinal))
        | _ -> [||]

let findType (name: string) : Type option =
    let inAssembly (assembly: Assembly) = Option.ofObj (assembly.GetType name)
    lock references (fun () -> Seq.tryPick inAssembly references)
    |> Option.orElseWith (fun () -> Option.ofObj (Type.GetType name))
    // The types of the runtime, such as 'I.Runtime.Bytes', which every program references.
    |> Option.orElseWith (fun () -> inAssembly typeof<I.Runtime.Bytes>.Assembly)
    |> Option.orElseWith (fun () ->
        platform.Value
        |> Seq.tryPick (fun a ->
            try inAssembly (Assembly.Load(AssemblyName a)) with :? IOException -> None))

/// Whether one of these namespaces has a type with this name, whose number of type parameters is one of 'arities'.
let isOpened (namespaces: string list) (arities: int list) (name: string) : bool =
    [ for space in namespaces do
          for arity in arities -> if arity = 0 then $"{space}.{name}" else $"{space}.{name}`{arity}" ]
    |> List.exists (fun name -> (findType name).IsSome)

/// Whether an i value of the kind of a type can be an instance of a .NET type, which the run time would not tell
/// apart. An i value is an 'Object', and can be what its own class is.
let holds (name: string) (kind: Ty) : bool =
    let representations =
        match kind with
        | Data -> [ typeof<int64>; typeof<double>; typeof<string>; typeof<obj[]>; typeof<I.Runtime.SetValue>; typeof<I.Runtime.Bytes> ]
        | Atom "Int"
        | Constant(LInt _) -> [ typeof<int64> ]
        | Atom "Float"
        | Constant(LFloat _) -> [ typeof<double> ]
        | Atom _
        | Constant(LStr _) -> [ typeof<string> ]
        | ArrayOf _ -> [ typeof<obj[]> ]
        | FunctionType _ -> [ typeof<I.Runtime.Function> ]
        | Con _
        | Open _ -> [ typeof<I.Runtime.SetValue> ]
        | _ -> []
    match findType name with
    | Some clr -> representations |> List.exists clr.IsAssignableFrom
    | None -> false

let private isDelegate (clr: Type) = clr.IsSubclassOf typeof<MulticastDelegate>

/// The conversion of what is the same in both directions. 'convert' is that of the elements of an array.
let private common (convert: Type -> Marshal option) (clr: Type) : Marshal option =
    if clr = typeof<int64> then Some MInt
    elif clr = typeof<double> then Some MFloat
    elif clr = typeof<string> then Some MString
    elif clr = typeof<bool> then Some MBoolean
    elif clr = typeof<Void> then Some MUnit
    elif clr.IsGenericParameter then Some MOpaque
    // A 'byte[]' of .NET is 'Bytes' in i.
    elif clr = typeof<byte[]> then Some MBytes
    elif (itemOf clr).IsSome then
        let item, isShared = (itemOf clr).Value
        convert item |> Option.map (fun m -> MArray(m, erased item, isShared))
    elif (Structs.tryFind clr).IsSome || (elementsOf clr).IsSome || not (casesOf clr).IsEmpty || not (namedCases clr).IsEmpty then Some(MStruct clr)
    // i waits for the result of a task, and has no value for the task.
    elif clr.IsPrimitive || clr.IsGenericType || clr.IsByRef || clr.IsPointer || clr.IsArray || (awaited clr).IsSome then None
    else Some(MObject clr)

/// The conversions of the parameters and the result of a delegate, if there are all.
let private signature (parameter: Type -> Marshal option) (result: Type -> Marshal option) (clr: Type) =
    let invoke = nonNull (clr.GetMethod "Invoke")
    let parameters = [ for p in invoke.GetParameters() -> parameter p.ParameterType ]
    match result invoke.ReturnType with
    | Some result when List.forall Option.isSome parameters -> Some(List.choose id parameters, result)
    | _ -> None

/// The conversion of what a .NET member returns or a delegate yields: a value, or a task of one.
let private awaitedBy (convert: Type -> Marshal option) (clr: Type) : Marshal option =
    match awaited clr with
    | Some result -> convert result |> Option.map (fun m -> MTask(erased clr, m))
    | None -> convert clr

/// The conversion of an i value to a .NET type.
let rec toClr (clr: Type) : Marshal option =
    // Arguments flow from .NET to i, and the result flows from i to .NET.
    if isDelegate clr then
        signature fromClr (awaitedBy toClr) clr |> Option.map (fun (parameters, result) -> MFunction(erased clr, parameters, result, 0))
    else common toClr clr

/// The conversion of a value of a .NET type to an i value.
and fromClr (clr: Type) : Marshal option =
    // The compiler writes the i function that calls the delegate.
    if isDelegate clr then
        signature toClr (awaitedBy fromClr) clr |> Option.map (fun (parameters, result) -> MCallable(erased clr, parameters, result))
    else common fromClr clr

/// The conversion of what a .NET member returns, which can be a task that i waits for.
let resultFrom (clr: Type) : Marshal option = awaitedBy fromClr clr
