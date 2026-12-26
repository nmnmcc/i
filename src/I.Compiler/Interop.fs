// SPDX-License-Identifier: GPL-3.0-or-later

/// Section 6 of SPEC.md: how i types and .NET types correspond, at the boundary of a foreign region.
module I.Compiler.Interop

open System
open System.Collections.Generic
open System.Collections.Immutable
open System.IO
open System.Reflection
open System.Threading.Tasks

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
    /// A nominal type to or from its .NET struct.
    | MRecord of Type
    /// A value of a type parameter, which crosses unchanged.
    | MOpaque
    /// A .NET task, or value task, whose result crosses as 'result'. i waits for it, without a thread.
    | MTask of taskType: Type * result: Marshal

/// The shape of an i type, as far as interop is concerned.
type Shape =
    | SInt
    | SFloat
    | SString
    | SBool
    | SUnit
    | SArray of Shape
    | SForeign of string
    | SFunction of Shape list * result: Shape
    /// A nominal type, by its internal name.
    | SRecord of string
    /// A type parameter of an exported method.
    | SParam of string
    /// 'Any', which is 'object'.
    | SAny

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

/// The .NET type of an array of i.
let sharedArray (item: Type) = typedefof<ImmutableArray<_>>.MakeGenericType item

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


/// The conversion of an array, if the .NET type is one, from that of its elements.
let private marshalArray (convert: Type -> Marshal option) (clr: Type) : Marshal option =
    itemOf clr |> Option.bind (fun (item, isShared) -> convert item |> Option.map (fun m -> MArray(m, item, isShared)))

/// The conversion of an i value of a shape to a .NET type.
let rec marshal (shape: Shape) (clr: Type) : Marshal option =
    match shape with
    | SInt when clr = typeof<int64> -> Some MInt
    | SFloat when clr = typeof<double> -> Some MFloat
    | SString when clr = typeof<string> -> Some MString
    | SBool when clr = typeof<bool> -> Some MBoolean
    | SUnit when clr = typeof<Void> -> Some MUnit
    | SAny when clr = typeof<obj> -> Some(MObject clr)
    // A generic method is instantiated with 'Object', which is what an i value is.
    | SParam _ when clr = typeof<obj> -> Some MOpaque
    | SFunction(arguments, result) when typeof<Delegate>.IsAssignableFrom clr && not clr.IsAbstract ->
        let invoke = nonNull (clr.GetMethod "Invoke")
        let parameters = invoke.GetParameters()
        if parameters.Length <> arguments.Length then None
        else
            // Arguments flow from .NET to i, and the result flows from i to .NET.
            let inward =
                List.map2 (fun a (p: ParameterInfo) -> marshalFrom a p.ParameterType) arguments (List.ofArray parameters)
            match marshalResult result invoke.ReturnType with
            | Some r when List.forall Option.isSome inward -> Some(MFunction(clr, List.choose id inward, r, 0))
            | _ -> None
    | SForeign name when clr = typeof<byte[]> && name = bytesName -> Some MBytes
    | SArray element -> marshalArray (marshal element) clr
    | SRecord name ->
        match Records.tryFind clr with
        | Some record when record.Name = name -> Some(MRecord clr)
        | _ -> None
    | SForeign name when findType name = Some clr -> Some(MObject clr)
    | _ -> None

/// The conversion of an i value to what a .NET member returns or a delegate yields: a value, or a task of one.
and marshalResult (shape: Shape) (clr: Type) : Marshal option =
    match awaited clr with
    | Some result -> marshal shape result |> Option.map (fun m -> MTask(clr, m))
    | None -> marshal shape clr

/// The conversion of a .NET value to an i value of a shape.
and marshalFrom (shape: Shape) (clr: Type) : Marshal option =
    match shape with
    | SFunction(arguments, result) when typeof<Delegate>.IsAssignableFrom clr ->
        let invoke = nonNull (clr.GetMethod "Invoke")
        let parameters = List.ofArray (invoke.GetParameters())
        if parameters.Length <> arguments.Length then None
        else
            // The compiler writes the i function that calls the delegate.
            let outward = List.map2 (fun a (p: ParameterInfo) -> marshal a p.ParameterType) arguments parameters
            match resultFrom result invoke.ReturnType with
            | Some inward when List.forall Option.isSome outward ->
                Some(MCallable(clr, List.choose id outward, inward))
            | _ -> None
    | SFunction _ -> None
    | SArray element -> marshalArray (marshalFrom element) clr
    | _ -> marshal shape clr

/// The conversion of what a .NET member returns, which can be a task that i waits for.
and resultFrom (shape: Shape) (clr: Type) : Marshal option =
    match awaited clr with
    | Some result -> marshalFrom shape result |> Option.map (fun m -> MTask(clr, m))
    | None -> marshalFrom shape clr

/// The i shape of a .NET type of a foreign region.
let rec shapeOf (clr: Type) : Shape option =
    // A task is its result to i, which waits for it.
    if (awaited clr).IsSome then shapeOf (awaited clr).Value
    elif clr = typeof<int64> then Some SInt
    elif clr = typeof<double> then Some SFloat
    elif clr = typeof<string> then Some SString
    elif clr = typeof<bool> then Some SBool
    elif clr = typeof<obj> then Some SAny
    elif (Records.tryFind clr).IsSome then Some(SRecord (Records.tryFind clr).Value.Name)
    elif clr = typeof<Void> then Some SUnit
    elif clr.IsGenericParameter then Some(SParam clr.Name)
    // A 'byte[]' of .NET is 'Bytes' in i.
    elif clr = typeof<byte[]> then Some(SForeign bytesName)
    elif (itemOf clr).IsSome then shapeOf (fst (itemOf clr).Value) |> Option.map SArray
    elif typeof<Delegate>.IsAssignableFrom clr then
        let invoke = nonNull (clr.GetMethod "Invoke")
        let parameters = [ for p in invoke.GetParameters() -> shapeOf p.ParameterType ]
        match shapeOf invoke.ReturnType with
        | Some result when List.forall Option.isSome parameters -> Some(SFunction(List.choose id parameters, result))
        | _ -> None
    elif clr.IsPrimitive || clr.IsGenericType || clr.IsByRef || clr.IsPointer then None
    else clr.FullName |> Option.ofObj |> Option.map SForeign

/// The .NET type that a value of an i shape has in a foreign region.
let rec clrType (shape: Shape) : Type option =
    match shape with
    | SInt -> Some typeof<int64>
    | SFloat -> Some typeof<double>
    | SString -> Some typeof<string>
    | SBool -> Some typeof<bool>
    | SUnit -> Some typeof<Void>
    | SArray element ->
        match element with
        | SUnit -> None
        | _ -> clrType element |> Option.map sharedArray
    | SForeign name -> findType name
    | SAny -> Some typeof<obj>
    // The caller declares the struct of a nominal type.
    | SRecord _
    | SParam _ -> None
    | SFunction(arguments, result) ->
        let parameters = List.map clrType arguments
        if List.exists Option.isNone parameters || List.contains SUnit arguments then None
        else
            let parameters = Array.ofList (List.choose id parameters)
            match result with
            | SUnit when parameters.Length = 0 -> Some typeof<Action>
            | SUnit -> Some(Linq.Expressions.Expression.GetActionType parameters)
            | _ -> clrType result |> Option.map (fun r -> Linq.Expressions.Expression.GetFuncType(Array.append parameters [| r |]))

/// Binds a static method of a foreign region, whose parameter types determine the i types.
let foreign (method': MethodInfo) (arguments: Shape list) (services: Type list) (result: Shape) : Method option =
    let parameters = method'.GetParameters() |> Array.truncate arguments.Length |> List.ofArray
    let parameters = List.map2 (fun s (p: ParameterInfo) -> marshal s p.ParameterType) arguments parameters
    match resultFrom result method'.ReturnType with
    | Some r when List.forall Option.isSome parameters ->
        Some
            { Method = method'
              Parameters = List.choose id parameters
              Result = r
              Services = services
              Variadic = false }
    | _ -> None
