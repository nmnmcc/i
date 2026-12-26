// SPDX-License-Identifier: GPL-3.0-or-later

/// The types of a generic function of i, as a region sees them. The delegate that reaches the function has 'Object' in place of
/// each type parameter, because every value of i is an object. So what the region passes and receives is converted in the
/// language of the region, where the type parameters have their types.
module internal I.Languages.Generics

open System
open System.Collections.Generic
open System.Collections.Immutable
open I.Compiler

/// How a language writes the parts of a conversion.
type Writer =
    { Type: ForeignType -> string
      /// A value, as an 'Object'.
      Box: string -> string
      /// An 'Object', as a value of a type parameter.
      Unbox: ForeignType -> string -> string
      /// What the elements of the tuple 'x' are used for, by their names. The tuple has this number of them.
      Elements: int -> (string list -> string) -> string
      /// A new value of a type.
      New: ForeignType -> string list -> string
      /// A delegate of a type, whose body gets the names of the parameters.
      Function: ForeignType -> int -> (string list -> string) -> string
      /// A value of a type, by the type of what is in a union. Each case gets the name of its value.
      Cases: ForeignType -> string -> (ForeignType * (string -> string)) list -> string
      /// A union of the language itself with other fields: the name of each case, the number of its fields, and what is made of
      /// them.
      Named: string -> (string * int * (string list -> string list)) list -> string
      /// A call of a function with type arguments.
      Call: string -> string list -> string -> string
      /// A function with type parameters and a parameter 'x'.
      Define: string -> string list -> ForeignType -> ForeignType -> string -> string }

let private erased t = Value(ForeignTypes.erased t)

/// The type that a part of a generic type has, where 'arguments' are those of the whole.
let rec private part (arguments: ForeignType list) (t: Type) : ForeignType =
    if t.IsGenericParameter then arguments[t.GenericParameterPosition]
    elif t.ContainsGenericParameters then
        ForeignTypes.applied (t.GetGenericTypeDefinition()) [ for a in t.GetGenericArguments() -> part arguments a ]
    else Value t

let rec private parametersIn (t: ForeignType) : string list =
    match t with
    | Value _ -> []
    | Generic name -> [ name ]
    | Applied(_, arguments) -> List.collect parametersIn arguments |> List.distinct

/// Collects the functions that convert the types of a region.
type Conversions(writer: Writer) =
    let names = Dictionary<ForeignType * bool, string>()
    let written = List<string>()

    /// The functions, which can call each other.
    member _.Functions = List.ofSeq written

    /// Converts a value: 'toI' from the type of the region to that with 'Object', and otherwise back.
    member x.Convert (toI: bool) (t: ForeignType) (value: string) : string =
        match t with
        | Value _ -> value
        | Generic _ -> if toI then writer.Box value else writer.Unbox t value
        | Applied(generic', arguments) ->
            let key = t, toI
            let name =
                match names.TryGetValue key with
                | true, name -> name
                | _ ->
                    // A type can contain itself, but only with the same arguments [4.2], so this ends.
                    let name = $"iConvert{names.Count}"
                    names[key] <- name
                    let from, upTo = if toI then t, erased t else erased t, t
                    written.Add(writer.Define name (parametersIn t) from upTo (x.Body(toI, upTo, generic', arguments)))
                    name
            writer.Call name (parametersIn t) value

    member private x.Body(toI: bool, target: ForeignType, generic': Type, arguments: ForeignType list) : string =
        let part = part arguments
        let side t = if toI then t else erased t
        if generic' = typedefof<ImmutableArray<_>> then
            let element = arguments.Head
            let other = if toI then erased element else element
            match element with
            // The runtime shares the array if the elements are objects for the region as well.
            | Generic _ ->
                let name = if toI then "Objects" else "Shared"
                $"{writer.Type(Value typeof<I.Runtime.Conversions>)}.{name}<{writer.Type element}>(x)"
            | _ ->
                let change = ForeignTypes.applied typedefof<Func<_, _>> [ side element; other ]
                let select = writer.Function change 1 (fun names -> x.Convert toI element names.Head)
                let owner = writer.Type(Value typeof<ImmutableArray>)
                $"{owner}.CreateRange<{writer.Type(side element)}, {writer.Type other}>(x, {select})"
        elif typeof<Delegate>.IsAssignableFrom generic' then
            let invoke = nonNull (generic'.GetMethod "Invoke")
            let parameters = [ for p in invoke.GetParameters() -> part p.ParameterType ]
            writer.Function target parameters.Length (fun names ->
                let given = List.map2 (x.Convert(not toI)) parameters names
                x.Convert toI (part invoke.ReturnType) $"""x.Invoke({String.Join(", ", given)})""")
        else
            match Interop.casesOf generic', Interop.namedCases generic' with
            | [], [] when (Interop.elementsOf generic').IsSome ->
                writer.Elements arguments.Length (List.map2 (x.Convert toI) arguments >> writer.New target)
            | [], [] ->
                // The constructor of the struct of a nominal type takes the fields in their order.
                let constructor = generic'.GetConstructors() |> Array.find (fun c -> c.GetParameters().Length > 0)
                writer.New target [ for p in constructor.GetParameters() -> x.Convert toI (part p.ParameterType) $"x.{p.Name}" ]
            | [], named ->
                writer.Named "x"
                    [ for case in named ->
                          let fields = [ for f in case.GetFields() -> part f.PropertyType ]
                          case.Name, fields.Length, List.map2 (x.Convert toI) fields ]
            | cases, _ ->
                [ for case in cases -> part (case.GetParameters()[0]).ParameterType ]
                // Whatever is none of the others is a value of the type parameter.
                |> List.sortBy _.IsGeneric
                |> List.map (fun case -> side case, fun name -> writer.New target [ x.Convert toI case name ])
                |> writer.Cases target "x.Value"
