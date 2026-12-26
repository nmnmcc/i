// SPDX-License-Identifier: GPL-3.0-or-later

/// The .NET structs that stand for nominal set types and for unions in foreign regions [6.4]. A struct is a value, as what it
/// stands for is: who has it can change it, and changes nothing that anybody else has. Every region of a program refers to
/// the same struct, so those that refer to each other are in a generated assembly of their own.
module I.Compiler.Structs

open System
open System.Collections.Generic
open System.IO
open System.Reflection
open System.Reflection.Emit
open System.Runtime.CompilerServices
open System.Security.Cryptography
open System.Text

/// A .NET type, as the definition of a struct writes it.
type ClrType =
    | Known of Type
    /// A type parameter of the definition, by its position.
    | Parameter of int
    /// The struct of a type of i, which its internal name says.
    | Defined of name: string * arguments: ClrType list
    /// An instance of a generic type of .NET, such as 'Func'.
    | Instance of generic': Type * arguments: ClrType list

type Body =
    /// The fields of a nominal type, in the order of its definition.
    | Fields of (string * ClrType) list
    /// What a union holds one of. The struct is what C# makes for a 'union' with these cases.
    | Cases of ClrType list

type Definition =
    { /// The internal name of the type.
      Name: string
      Parameters: string list
      Body: Body
      /// The labels of the fields of a nominal type as i writes them, none for a position.
      Labels: string option list }

type Struct =
    { /// Without arguments, if the type has parameters.
      Type: Type
      /// The internal name of the type of i.
      Name: string
      /// The assembly on disk, for the compilers of regions.
      Path: string }

let private structs = Dictionary<Type, Struct>()

/// The struct that a .NET type is, or is an instance of.
let tryFind (t: Type) : Struct option =
    let t = if t.IsGenericType then t.GetGenericTypeDefinition() else t
    lock structs (fun () ->
        match structs.TryGetValue t with
        | true, s -> Some s
        | _ -> None)

/// The name of the struct of a type.
let structName (name: string) = (Modules.display name).TrimStart '#'

/// The types that the body of a definition writes.
let typesOf (body: Body) : ClrType list =
    match body with
    | Fields fields -> List.map snd fields
    | Cases cases -> cases

/// The internal names of the structs in a type.
let rec mentioned (t: ClrType) : string list =
    match t with
    | Known _
    | Parameter _ -> []
    | Defined(name, arguments) -> name :: List.collect mentioned arguments
    | Instance(_, arguments) -> List.collect mentioned arguments

/// The .NET type that is written, where 'find' knows the structs.
let rec resolve (parameters: Type list) (find: string -> Type) (t: ClrType) : Type =
    let applied (generic': Type) arguments =
        if List.isEmpty arguments then generic'
        else generic'.MakeGenericType [| for a in arguments -> resolve parameters find a |]
    match t with
    | Known t -> t
    | Parameter i -> parameters[i]
    | Defined(name, arguments) -> applied (find name) arguments
    | Instance(generic', arguments) -> applied generic' arguments

/// Defines the members of the struct of a nominal type: its fields, and what takes and gives all of them.
let private defineFields (t: TypeBuilder) (self: Type) (fields: (string * Type) list) =
    let defined =
        [ for name, fieldType in fields ->
              let field = t.DefineField(name, fieldType, FieldAttributes.Public) :> FieldInfo
              // The code of a generic type refers to the fields of its own instance.
              if self.IsGenericType then TypeBuilder.GetField(self, field) else field ]
    let types = Array.ofList (List.map snd fields)
    let constructor = t.DefineConstructor(MethodAttributes.Public, CallingConventions.Standard, types)
    let il = constructor.GetILGenerator()
    defined |> List.iteri (fun i field ->
        constructor.DefineParameter(i + 1, ParameterAttributes.None, field.Name) |> ignore
        il.Emit OpCodes.Ldarg_0
        il.Emit(OpCodes.Ldarg, int16 (i + 1))
        il.Emit(OpCodes.Stfld, field))
    il.Emit OpCodes.Ret
    if not fields.IsEmpty then
        // C# matches the pattern 'Point(var x, var y)' with this method.
        let parameters = [| for fieldType in types -> fieldType.MakeByRefType() |]
        let deconstruct =
            t.DefineMethod("Deconstruct", MethodAttributes.Public ||| MethodAttributes.HideBySig, typeof<Void>, parameters)
        let il = deconstruct.GetILGenerator()
        defined |> List.iteri (fun i field ->
            deconstruct.DefineParameter(i + 1, ParameterAttributes.Out, field.Name) |> ignore
            il.Emit(OpCodes.Ldarg, int16 (i + 1))
            il.Emit OpCodes.Ldarg_0
            il.Emit(OpCodes.Ldfld, field)
            il.Emit(OpCodes.Stobj, types[i]))
        il.Emit OpCodes.Ret
    defined

/// Defines 'ToString', as records of C# have it, which writes the source that 'show' gives the value, also where a region
/// passes the struct to a generic function of i.
let private defineSource (t: TypeBuilder) (name: string) (labels: string option list) (fields: (FieldInfo * Type) list) =
    // Positions first, and then the labels in their order, as 'show' writes a set.
    let written =
        List.zip labels fields
        |> List.sortWith (fun (a, _) (b, _) ->
            match a, b with
            | Some a, Some b -> String.CompareOrdinal(a, b)
            | None, Some _ -> -1
            | Some _, None -> 1
            | None, None -> 0)
    let method' =
        t.DefineMethod("ToString", MethodAttributes.Public ||| MethodAttributes.HideBySig ||| MethodAttributes.Virtual, typeof<string>, Type.EmptyTypes)
    let il = method'.GetILGenerator()
    /// Pushes a new array and stores what 'push' pushes at each index that has something.
    let array (element: Type) (push: (unit -> unit) option list) =
        il.Emit(OpCodes.Ldc_I4, push.Length)
        il.Emit(OpCodes.Newarr, element)
        push |> List.iteri (fun at ->
            Option.iter (fun push ->
                il.Emit OpCodes.Dup
                il.Emit(OpCodes.Ldc_I4, at)
                push ()
                il.Emit OpCodes.Stelem_Ref))
    il.Emit(OpCodes.Ldstr, name)
    array typeof<string> [ for label, _ in written -> label |> Option.map (fun label () -> il.Emit(OpCodes.Ldstr, label)) ]
    array
        typeof<obj>
        [ for _, (field, fieldType) in written ->
              Some(fun () ->
                  il.Emit OpCodes.Ldarg_0
                  il.Emit(OpCodes.Ldfld, field)
                  il.Emit(OpCodes.Box, fieldType)) ]
    il.Emit(OpCodes.Call, nonNull (typeof<I.Runtime.Runtime>.GetMethod "ShowStruct"))
    il.Emit OpCodes.Ret

/// Defines the members of a union, as C# does for 'union T(A, B)'.
let private defineCases (t: TypeBuilder) (self: Type) (cases: Type list) =
    t.SetCustomAttribute(CustomAttributeBuilder(nonNull (typeof<UnionAttribute>.GetConstructor Type.EmptyTypes), [||]))
    t.AddInterfaceImplementation typeof<IUnion>
    let value =
        let field = t.DefineField("value", typeof<obj>, FieldAttributes.Private ||| FieldAttributes.InitOnly) :> FieldInfo
        if self.IsGenericType then TypeBuilder.GetField(self, field) else field
    for case in cases do
        let constructor = t.DefineConstructor(MethodAttributes.Public, CallingConventions.Standard, [| case |])
        constructor.DefineParameter(1, ParameterAttributes.None, "value") |> ignore
        let il = constructor.GetILGenerator()
        il.Emit OpCodes.Ldarg_0
        il.Emit OpCodes.Ldarg_1
        // This leaves a value that is an object already as it is.
        il.Emit(OpCodes.Box, case)
        il.Emit(OpCodes.Stfld, value)
        il.Emit OpCodes.Ret
    let getter =
        t.DefineMethod(
            "get_Value",
            MethodAttributes.Public ||| MethodAttributes.HideBySig ||| MethodAttributes.SpecialName ||| MethodAttributes.Virtual
            ||| MethodAttributes.Final ||| MethodAttributes.NewSlot,
            typeof<obj>,
            Type.EmptyTypes)
    let il = getter.GetILGenerator()
    il.Emit OpCodes.Ldarg_0
    il.Emit(OpCodes.Ldfld, value)
    il.Emit OpCodes.Ret
    t.DefineProperty("Value", PropertyAttributes.None, typeof<obj>, null).SetGetMethod getter

/// Declares structs that refer to each other. 'declared' has the others that they refer to.
let declare (definitions: Definition list) (declared: IReadOnlyDictionary<string, Struct>) : Struct list =
    /// The name of the type in its assembly, which counts the parameters as those of .NET do.
    let clrName (d: Definition) =
        structName d.Name + (if d.Parameters.IsEmpty then "" else $"`{d.Parameters.Length}")
    for _, same in definitions |> List.groupBy clrName do
        match same with
        | first :: second :: _ ->
            failHere "6.4" $"'{Modules.display first.Name}' and '{Modules.display second.Name}' have the same .NET name."
        | _ -> ()
    /// All that decides what a type is.
    let rec written (t: ClrType) : string =
        let applied name arguments = $"""{name}<{String.Join(", ", List.map written arguments)}>"""
        match t with
        | Known t -> string t.AssemblyQualifiedName
        | Parameter i -> string i
        | Defined(name, arguments) ->
            let name =
                match declared.TryGetValue name with
                | true, s -> string s.Type.AssemblyQualifiedName
                | _ -> name
            applied name arguments
        | Instance(generic', arguments) -> applied (string generic'.AssemblyQualifiedName) arguments
    let signature =
        String.Join("\n",
            [ for d in definitions ->
                  let body =
                      match d.Body with
                      | Fields fields -> "fields " + String.Join(";", [ for name, t in fields -> $"{name}:{written t}" ])
                      | Cases cases -> "cases " + String.Join(";", List.map written cases)
                  let labels = String.Join(",", [ for label in d.Labels -> defaultArg label "" ])
                  $"""{d.Name}[{String.Join(",", d.Parameters)}] {body} {labels}""" ])
    let assemblyName = "i.types." + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes signature), 0, 8)
    let builder = PersistedAssemblyBuilder(AssemblyName assemblyName, typeof<obj>.Assembly)
    let moduleBuilder = builder.DefineDynamicModule assemblyName
    let builders =
        dict [ for d in definitions ->
                   let t =
                       moduleBuilder.DefineType(
                           clrName d,
                           TypeAttributes.Public ||| TypeAttributes.Sealed ||| TypeAttributes.SequentialLayout,
                           typeof<ValueType>)
                   let parameters =
                       if d.Parameters.IsEmpty then []
                       else [ for p in t.DefineGenericParameters(Array.ofList d.Parameters) -> p :> Type ]
                   d.Name, (t, parameters) ]
    let find (name: string) : Type =
        match builders.TryGetValue name with
        | true, (t, _) -> t
        | _ -> declared[name].Type
    for d in definitions do
        let t, parameters = builders[d.Name]
        let self = if parameters.IsEmpty then t :> Type else t.MakeGenericType(Array.ofList parameters)
        let resolve = resolve parameters find
        match d.Body with
        | Fields fields ->
            let types = [ for name, field in fields -> name, resolve field ]
            let defined = defineFields t self types
            defineSource t (Modules.display d.Name) d.Labels (List.zip defined (List.map snd types))
        | Cases cases -> defineCases t self (List.map resolve cases)
    for t, _ in builders.Values do t.CreateType() |> ignore
    use stream = new MemoryStream()
    builder.Save stream
    let image = stream.ToArray()
    let directory = Path.Combine(Path.GetTempPath(), "i-types")
    Directory.CreateDirectory directory |> ignore
    let path = Path.Combine(directory, assemblyName + ".dll")
    // Other compilations can write the same structs at the same time, so the file appears whole or not at all.
    if not (File.Exists path) then
        let temporary = Path.Combine(directory, Path.GetRandomFileName())
        File.WriteAllBytes(temporary, image)
        try File.Move(temporary, path)
        with :? IOException when File.Exists path -> File.Delete temporary
    let assembly = Languages.Load image
    [ for d in definitions do
          let s = { Type = nonNull (assembly.GetType(clrName d)); Name = d.Name; Path = path }
          lock structs (fun () -> structs[s.Type] <- s)
          yield s ]
