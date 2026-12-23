// SPDX-License-Identifier: GPL-3.0-or-later

/// Section 6 of SPEC.md: binds an '@extern' string and its written type to a .NET member.
module I.Compiler.Interop

open System
open System.Collections.Generic
open System.IO
open System.Reflection

/// How a value crosses between i and .NET.
type Marshal =
    /// Int to or from a .NET integral type.
    | MInteger of Type
    /// Float to or from Double or Single.
    | MReal of Type
    | MString
    | MBoolean
    | MUnit
    | MArray of Marshal * element: Type
    | MObject of Type
    /// An i function as a delegate, which .NET code calls.
    /// The last 'needs' parameters of the delegate are services.
    | MFunction of delegate': Type * parameters: Marshal list * result: Marshal * needs: int
    /// A nominal type to or from its .NET class.
    | MRecord of Type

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

type Method =
    { Member: MethodBase
      /// The first i argument is the receiver.
      Instance: bool
      Parameters: Marshal list
      Result: Marshal
      /// The classes of the services that the method receives after its arguments [6.5].
      Services: Type list }

type Implemented =
    { Method: MethodInfo
      Label: string
      Parameters: Marshal list
      Result: Marshal }

type Binding =
    /// A function of the runtime library.
    | Intrinsic of string
    | Call of Method
    /// A static field or a constant.
    | ReadField of FieldInfo * Marshal
    /// A class that implements an interface by calling i functions.
    | Implement of Type * Implemented list

/// The assemblies that the program references in addition to .NET.
let private references = List<Assembly>()
let private paths = List<string>()

/// The paths of the referenced assemblies.
let referencePaths () = lock references (fun () -> List.ofSeq paths)

let addReference (path: string) =
    let assembly = Assembly.LoadFrom(Path.GetFullPath path)
    lock references (fun () ->
        references.Add assembly
        paths.Add(Path.GetFullPath path))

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
    |> Option.orElseWith (fun () ->
        platform.Value
        |> Seq.tryPick (fun a ->
            try inAssembly (Assembly.Load(AssemblyName a)) with :? IOException -> None))

let private integers =
    [ typeof<int64>; typeof<int>; typeof<int16>; typeof<sbyte>; typeof<byte>; typeof<uint16>; typeof<uint32>; typeof<uint64> ]

/// Returns how a value of an i shape converts to a .NET type, and a cost that ranks overloads.
let rec private convert (shape: Shape) (clr: Type) : (Marshal * int) option =
    match shape with
    | SInt when integers |> List.contains clr -> Some(MInteger clr, (if clr = typeof<int64> then 0 else 1))
    | SFloat when clr = typeof<double> -> Some(MReal clr, 0)
    | SFloat when clr = typeof<single> -> Some(MReal clr, 1)
    | SString when clr = typeof<string> -> Some(MString, 0)
    | SBool when clr = typeof<bool> -> Some(MBoolean, 0)
    | SUnit when clr = typeof<Void> -> Some(MUnit, 0)
    | SFunction(arguments, result) when typeof<Delegate>.IsAssignableFrom clr && not clr.IsAbstract ->
        let invoke = nonNull (clr.GetMethod "Invoke")
        let parameters = invoke.GetParameters()
        if parameters.Length <> arguments.Length then None
        else
            // Arguments flow from .NET to i, and the result flows from i to .NET.
            let inward =
                List.map2 (fun a (p: ParameterInfo) -> data a p.ParameterType) arguments (List.ofArray parameters)
            match convert result invoke.ReturnType with
            | Some(r, cost) when List.forall Option.isSome inward ->
                Some(MFunction(clr, List.choose id inward, r, 0), cost)
            | _ -> None
    | SArray element when clr.IsSZArray ->
        let item = nonNull (clr.GetElementType())
        convert element item |> Option.map (fun (m, cost) -> MArray(m, item), cost)
    | SRecord name ->
        match Records.tryFind clr with
        | Some record when record.Name = name -> Some(MRecord clr, 0)
        | _ -> None
    | SForeign name ->
        match findType name with
        | Some t when t = clr -> Some(MObject clr, 0)
        | Some t when clr.IsAssignableFrom t || t.IsAssignableFrom clr -> Some(MObject clr, 2)
        | _ -> None
    | _ -> None

/// A value that .NET passes to i. Functions cannot pass in this direction.
and private data (shape: Shape) (clr: Type) : Marshal option =
    match shape with
    // 'Conversions.FromClr' wraps a delegate in an i function.
    | SFunction _ when typeof<Delegate>.IsAssignableFrom clr -> Some(MObject clr)
    | SFunction _ -> None
    | SForeign name ->
        match findType name with
        | Some t when t.IsAssignableFrom clr -> Some(MObject clr)
        | _ -> None
    | _ -> convert shape clr |> Option.map fst

/// The i shape of a .NET type of a foreign region.
let rec shapeOf (clr: Type) : Shape option =
    if clr = typeof<int64> then Some SInt
    elif clr = typeof<double> then Some SFloat
    elif clr = typeof<string> then Some SString
    elif clr = typeof<bool> then Some SBool
    elif (Records.tryFind clr).IsSome then Some(SRecord (Records.tryFind clr).Value.Name)
    elif clr = typeof<Void> then Some SUnit
    elif clr.IsSZArray then shapeOf (nonNull (clr.GetElementType())) |> Option.map SArray
    elif typeof<Delegate>.IsAssignableFrom clr then
        let invoke = nonNull (clr.GetMethod "Invoke")
        let parameters = [ for p in invoke.GetParameters() -> shapeOf p.ParameterType ]
        match shapeOf invoke.ReturnType with
        | Some result when List.forall Option.isSome parameters -> Some(SFunction(List.choose id parameters, result))
        | _ -> None
    elif integers |> List.contains clr || clr = typeof<single> || clr.IsGenericType || clr.IsByRef || clr.IsPointer then None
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
        | SUnit
        | SFunction _ -> None
        | _ -> clrType element |> Option.map (fun t -> t.MakeArrayType())
    | SForeign name -> findType name
    // The caller declares the class of a nominal type.
    | SRecord _ -> None
    | SFunction(arguments, result) ->
        let parameters = List.map clrType arguments
        if List.exists Option.isNone parameters || List.contains SUnit arguments then None
        else
            let parameters = Array.ofList (List.choose id parameters)
            match result with
            | SUnit when parameters.Length = 0 -> Some typeof<Action>
            | SUnit -> Some(Linq.Expressions.Expression.GetActionType parameters)
            | _ -> clrType result |> Option.map (fun r -> Linq.Expressions.Expression.GetFuncType(Array.append parameters [| r |]))

let private convertAll (shapes: Shape list) (parameters: ParameterInfo[]) =
    if shapes.Length <> parameters.Length then None
    else
        let converted = List.map2 (fun s (p: ParameterInfo) -> convert s p.ParameterType) shapes (List.ofArray parameters)
        if List.forall Option.isSome converted then
            let values = List.choose id converted
            Some(List.map fst values, List.sumBy snd values)
        else None

/// A result converts in the opposite direction, so a .NET base class does not satisfy a derived i type.
let private convertResult (shape: Shape) (clr: Type) = data shape clr

let private error message = failHere "6.2" message

let private declaringType name =
    match findType name with
    | Some t -> t
    | None -> error $"The .NET type '{name}' was not found."

let private receiverFits (shape: Shape) (declaring: Type) =
    match shape with
    | SForeign _
    | SString
    | SInt
    | SFloat
    | SBool -> (convert shape declaring).IsSome
    | _ -> false

let private choose (target: string) (candidates: (int * Method) list) =
    match candidates |> List.sortBy fst with
    | [] -> error $"No .NET member matches '{target}' with this type."
    | [ _, m ] -> m
    | (a, m) :: (b, _) :: _ when a < b -> m
    | _ -> error $"The call to '{target}' is ambiguous."

/// Binds a member that has a function type.
let bind (target: string) (arguments: Shape list) (result: Shape) : Binding =
    let candidate instance (m: MethodBase) (returns: Type) (shapes: Shape list) =
        match convertAll shapes (m.GetParameters()), convertResult result returns with
        | Some(parameters, cost), Some r -> Some(cost, { Member = m; Instance = instance; Parameters = parameters; Result = r; Services = [] })
        | _ -> None
    if target.StartsWith("new ", StringComparison.Ordinal) then
        let t = declaringType (target.Substring 4)
        t.GetConstructors()
        |> Seq.choose (fun c -> candidate false c t arguments)
        |> List.ofSeq
        |> choose target
        |> Call
    else
        let dot = target.LastIndexOf '.'
        if dot <= 0 then error $"'{target}' is not a qualified .NET member name."
        let t = declaringType (target.Substring(0, dot))
        let name = target.Substring(dot + 1)
        let flags = BindingFlags.Public ||| BindingFlags.Static ||| BindingFlags.Instance
        let methods =
            t.GetMember(name, MemberTypes.Method ||| MemberTypes.Property, flags)
            |> Seq.collect (function
                | :? MethodInfo as m when not m.IsGenericMethodDefinition -> [ m ]
                | :? PropertyInfo as p -> Option.toList (Option.ofObj (p.GetGetMethod()))
                | _ -> [])
        let matches =
            [ for m in methods do
                  if m.IsStatic then yield! Option.toList (candidate false m m.ReturnType arguments)
                  else
                      match arguments with
                      | receiver :: rest when receiverFits receiver t ->
                          yield! Option.toList (candidate true m m.ReturnType rest)
                      | _ -> () ]
        match matches, Option.ofObj (t.GetField(name, BindingFlags.Public ||| BindingFlags.Static)), arguments with
        | [], Some field, [] ->
            match convertResult result field.FieldType with
            | Some m -> ReadField(field, m)
            | None -> error $"The type of the field '{target}' does not match."
        | _ -> Call(choose target matches)

/// Binds a static method of a foreign region, whose parameter types determine the i types.
let foreign (method': MethodInfo) (arguments: Shape list) (services: Type list) (result: Shape) : Binding option =
    let parameters = method'.GetParameters() |> Array.truncate arguments.Length
    match convertAll arguments parameters, data result method'.ReturnType with
    | Some(parameters, _), Some r ->
        Some(Call { Member = method'; Instance = false; Parameters = parameters; Result = r; Services = services })
    | _ -> None

/// The conversion of an i value of a shape to a .NET type, as for an argument.
let marshal (shape: Shape) (clr: Type) : Marshal option = convert shape clr |> Option.map fst

/// The conversion of a .NET value to an i value of a shape, as for a result.
let marshalFrom (shape: Shape) (clr: Type) : Marshal option = data shape clr

/// The label that implements a .NET method. Labels start with a lowercase letter.
let labelOf (methodName: string) = string (Char.ToLowerInvariant methodName[0]) + methodName.Substring 1

/// Binds an implementation of an interface. Each method needs a function whose label is its name in camel case.
let implement (name: string) (methods: (string * Shape list * Shape) list) : Binding =
    let error message = failHere "6.4" message
    let t = declaringType name
    if not t.IsInterface then error $"'{name}' is not an interface."
    let members =
        [| yield t
           yield! t.GetInterfaces() |]
        |> Array.collect (fun i -> i.GetMethods())
    let labels = set [ for label, _, _ in methods -> label ]
    let implemented =
        [ for m in members do
              if m.IsAbstract then
                  match methods |> List.tryFind (fun (label, _, _) -> label = labelOf m.Name) with
                  | None -> error $"The interface method '{m.Name}' has no implementation. Add the label '{labelOf m.Name}'."
                  | Some(label, arguments, result) ->
                      // Arguments flow from .NET to i, and the result flows from i to .NET.
                      let parameters = m.GetParameters() |> List.ofArray
                      if parameters.Length <> arguments.Length then error $"'{m.Name}' takes a different number of arguments."
                      let inward =
                          List.map2 (fun s (p: ParameterInfo) ->
                              match convertResult s p.ParameterType with
                              | Some c -> c
                              | None -> error $"A parameter type of '{m.Name}' does not match.") arguments parameters
                      match convert result m.ReturnType with
                      | Some(r, _) -> yield { Method = m; Label = label; Parameters = inward; Result = r }
                      | None -> error $"The return type of '{m.Name}' does not match." ]
    let extra = Set.difference labels (set [ for m in implemented -> m.Label ])
    if not extra.IsEmpty then error $"'{name}' has no method for the label '{extra.MinimumElement}'."
    Implement(t, implemented)
