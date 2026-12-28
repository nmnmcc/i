// SPDX-License-Identifier: GPL-3.0-or-later

/// The .NET types in which a foreign region sees the types of i [6.2] [6.4].
namespace I.Compiler

open System
open System.Collections.Generic
open System.Collections.Immutable
open FSharp.Reflection
open I.Compiler.Structs

/// Where the values of a type come from, which decides how exact its .NET type must be. .NET has none for a literal type and for
/// 'Data', so it can receive the values as those of a larger type, but not send them.
type private Direction =
    | FromI
    | ToI
    | Both

/// Finds the .NET types for a region of a file. 'types' are those that the region can see, with their names there. A union
/// that has no name where it is written is the first of them that has its cases. 'own' are the generic unions of the language.
type Signatures(algebra: Algebra, file: int, types: (string * Def) list, own: Type list) =
    let unions = [ for _, d in types do if not d.IsNominal then yield d ]
    /// The structs that types of i have, or None for a type that has none. One that is being defined counts as having one.
    let definitions = Dictionary<string, Definition option>()
    let declared = Dictionary<string, Struct>()
    /// Why a type has no struct, and why a function has no signature.
    let reasons = Dictionary<string, string>()

    let opposite direction =
        match direction with
        | FromI -> ToI
        | ToI -> FromI
        | Both -> Both

    let isBit (t: Ty) =
        match t with
        | Con(Some d, [], []) -> d.Name = "#True" || d.Name = "#False"
        | _ -> false

    /// The members of a type, as .NET sees them.
    let membersOf direction (t: Ty) : Ty list =
        match direction, algebra.Members t with
        | FromI, members when members |> List.exists (function Constant _ | Data -> true | _ -> false) ->
            [ for m in members ->
                  match m with
                  | Constant literal -> Atom(baseOf literal)
                  | Data -> Top
                  | _ -> m ]
            |> algebra.UnionOf
            |> algebra.Members
        | _, members -> members

    /// Tells the cases of a union apart. i sees of an array and of a function only that it is one, and which constructor made a set.
    let kindOf (case: ClrType) =
        match case with
        | Known t -> string t.FullName
        | Parameter i -> string i
        | Defined(name, _) -> name
        | Instance(generic', _) when generic' = typedefof<ImmutableArray<_>> -> "Array"
        | Instance(generic', _) when (Interop.elementsOf generic').IsSome -> string generic'.FullName
        | Instance _ -> "Function"

    let uses (name: string) : string list =
        match definitions[name] with
        | Some d -> typesOf d.Body |> List.collect mentioned
        | None -> []

    /// Why a type has no .NET type, where its definition has said so, which the reason of a type that uses it goes on with.
    let becauseOf (t: Ty) : string =
        let definition =
            match t with
            | App(d, _) -> Some d
            | _ ->
                match algebra.Members t with
                | [ Con(Some d, _, _) ] -> Some d
                | members -> unions |> List.tryFind (fun d -> (algebra.Named(d, Union members)).IsSome)
        match definition with
        | Some d when reasons.ContainsKey d.Name -> $": {reasons[d.Name]}"
        | _ -> ""

    /// The .NET type of the values of a type. 'parameters' are those of the definition in which it stands.
    let rec value (direction: Direction) (parameters: Var list) (t: Ty) : ClrType option =
        let members = membersOf direction t
        let named =
            match t with
            | _ when members.Length > 1 && (ownOf direction parameters members).IsSome -> ownOf direction parameters members
            | App(d, arguments) when not d.IsNominal && isUnion d -> applied direction parameters d arguments
            | _ -> None
        if named.IsSome then named
        else
            match members with
            | [ Top ] -> Some(Known typeof<obj>)
            | [ Atom "Int" ] -> Some(Known typeof<int64>)
            | [ Atom "Float" ] -> Some(Known typeof<double>)
            | [ Atom "String" ] -> Some(Known typeof<string>)
            | [ Foreign name ] -> Interop.findType name |> Option.map Known
            | [ TVar v ] -> parameters |> List.tryFindIndex ((=) v) |> Option.map Parameter
            | [ Con(None, keys, parts) ] when keys |> List.forall (function KPos _ -> true | _ -> false) ->
                let elements = parts |> List.map (value direction parameters)
                match Interop.tupleOf keys.Length with
                | Some tuple when keys.IsEmpty -> Some(Known tuple)
                | Some tuple when List.forall Option.isSome elements -> Some(Instance(tuple, List.choose id elements))
                | _ -> None
            | [ a; b ] when isBit a && isBit b -> Some(Known typeof<bool>)
            | [ ArrayOf element ] ->
                value direction parameters element |> Option.map (fun item -> Instance(typedefof<ImmutableArray<_>>, [ item ]))
            | [ FunctionType([], [ a ]) ] when a.Needs = noNeed -> delegateOf direction parameters a
            | [ Con(Some d, _, _) as one ] when not (isBit one) ->
                match algebra.Named(d, one) with
                | Some(App(_, arguments)) -> applied direction parameters d arguments
                | _ -> None
            | _ :: _ :: _ as members ->
                unions
                |> List.tryPick (fun d ->
                    match algebra.Named(d, Union members) with
                    | Some(App(_, arguments)) -> applied direction parameters d arguments
                    | _ -> None)
            | _ -> None

    /// The .NET type of the result of a function. One that returns '()' returns nothing there.
    and result direction parameters (t: Ty) : ClrType option =
        value direction parameters t |> Option.map (fun t -> if t = Known typeof<ValueTuple> then Known typeof<Void> else t)

    and delegateOf direction parameters (a: Signature) : ClrType option =
        match algebra.Members a.Input with
        | [ Con(None, keys, parts) ] when keys.Length <= 16 && keys |> List.forall (function KPos _ -> true | _ -> false) ->
            let arguments = parts |> List.map (value (opposite direction) parameters)
            match result direction parameters a.Output with
            | Some result when List.forall Option.isSome arguments ->
                let arguments = List.choose id arguments
                let any count = Array.create count typeof<obj>
                match arguments, result with
                | [], Known t when t = typeof<Void> -> Some(Known typeof<Action>)
                | _, Known t when t = typeof<Void> ->
                    let action = Linq.Expressions.Expression.GetActionType(any arguments.Length)
                    Some(Instance(action.GetGenericTypeDefinition(), arguments))
                | _ ->
                    let func = Linq.Expressions.Expression.GetFuncType(any (arguments.Length + 1))
                    Some(Instance(func.GetGenericTypeDefinition(), arguments @ [ result ]))
            | _ -> None
        | _ -> None

    /// Whether a name stands for several types, and not for 'Bool'.
    and isUnion (d: Def) : bool =
        d.Body.IsSome
        && match algebra.Members(TypeConstructors.applied d) with
           | [ a; b ] when isBit a && isBit b -> false
           | members -> members.Length > 1

    /// The union of the language whose cases stand for these members: 'option' of F# has 'None' and 'Some', as 'Option' does.
    and ownOf direction parameters (members: Ty list) : ClrType option =
        own
        |> List.tryPick (fun union ->
            let cases = Interop.namedCases union
            /// The type of each field of a case, if the nominal type that it stands for is a member.
            let given (case: UnionCaseInfo) : (Type * Ty) list option =
                let fields = List.ofArray (case.GetFields())
                members
                |> List.tryPick (function
                    | Con(Some d, keys, parts) when List.contains ("#" + case.Name, d) types && d.Written.Length = fields.Length ->
                        Some [ for key, field in List.zip d.Written fields -> field.PropertyType, parts[List.findIndex ((=) key) keys] ]
                    | _ -> None)
            let found = List.map given cases
            if members.Length <> cases.Length || List.exists Option.isNone found then None
            else
                let found = found |> List.collect Option.get |> List.map (fun (field, t) -> field, value direction parameters t)
                let arguments = [ for p in union.GetGenericArguments() -> found |> List.tryFind (fst >> (=) p) |> Option.bind snd ]
                if List.forall Option.isSome arguments then Some(Instance(union, List.choose id arguments)) else None)

    /// The struct of a name with arguments, if it has one.
    and applied direction parameters (d: Def) (arguments: Ty list) : ClrType option =
        if not (definitions.ContainsKey d.Name) then
            definitions[d.Name] <- Some { Name = d.Name; Parameters = []; Body = Cases []; Labels = [] }
            definitions[d.Name] <-
                bodyOf d
                |> Option.map (fun body ->
                    { Name = d.Name
                      Parameters = [ for v in d.Params -> v.Name ]
                      Body = body
                      Labels = [ for key in d.Written -> match key with KLab label -> Some label | KPos _ -> None ] })
        // A function in the type can receive what the argument stands for, so that it goes in both directions.
        let direction =
            if algebra.Covariant(TypeConstructors.applied d, Set.ofList d.Params, HashSet()) then direction else Both
        let arguments = arguments |> List.map (value direction parameters)
        if definitions[d.Name].IsSome && List.forall Option.isSome arguments then
            Some(Defined(d.Name, List.choose id arguments))
        else None

    and bodyOf (d: Def) : Body option =
        let refuse reason =
            reasons[d.Name] <- reason
            None
        /// The .NET types of the parts, which 'told' tells apart in a message.
        let all (parts: (string * Ty) list) =
            let types = [ for told, part in parts -> told, part, value Both d.Params part ]
            match types |> List.tryFind (fun (_, _, t) -> t.IsNone) with
            | Some(told, part, _) -> refuse $"{told}{algebra.Show part}, has no .NET type{becauseOf part}"
            | None -> Some [ for _, _, t in types -> t.Value ]
        match d.Body with
        // The keys that another module does not show have no place in a region [3.14].
        | Some(Con(Some _, keys, parts)) when keys.IsEmpty || d.Hidden < 0 || d.Hidden = file ->
            let spelled key =
                match key with
                | KLab label -> Names.pascal label
                | KPos n -> $"Item{n + 1}"
            if (keys |> List.distinctBy spelled).Length < keys.Length then
                failHere "6.4" $"Two labels of '{Modules.display d.Name}' have the same .NET name."
            // The constructor takes the labels in the order of the definition.
            all [ for key in d.Written do
                      let told = match key with KLab label -> $"the type of '{label}', " | KPos _ -> "one of its types, "
                      yield told, parts[List.findIndex ((=) key) keys] ]
            |> Option.map (fun types -> Fields(List.zip (List.map spelled d.Written) types))
        | Some(Con(Some _, _, _)) -> refuse "another module keeps its keys to itself"
        | Some _ when not d.IsNominal && isUnion d ->
            let bits, others = algebra.Members(TypeConstructors.applied d) |> List.partition isBit
            // One of the two values of 'Bool' has no type in .NET.
            match all [ for m in (if bits.Length = 2 then others else bits @ others) -> "one of its cases, ", m ] with
            | Some cases when (List.distinctBy kindOf cases).Length < cases.Length ->
                refuse "i cannot tell its cases apart"
            | Some cases -> Some(Cases(if bits.Length = 2 then Known typeof<bool> :: cases else cases))
            | None -> None
        | _ -> refuse "a set with any number of keys has no .NET type"

    /// Declares the struct of a name with those that it refers to, if they all have one.
    let declare (name: string) : Struct option =
        let reached = HashSet<string>()
        let rec reach name = if reached.Add name then List.iter reach (uses name)
        reach name
        // A type that refers to one without a struct has none either.
        let isBroken name = definitions[name].IsSome && uses name |> List.exists (fun other -> definitions[other].IsNone)
        let mutable broken = Seq.filter isBroken reached |> List.ofSeq
        while not broken.IsEmpty do
            for name in broken do
                let other = uses name |> List.find (fun other -> definitions[other].IsNone)
                reasons[name] <- $"it contains {Modules.display other}, which has none"
                definitions[name] <- None
            broken <- Seq.filter isBroken reached |> List.ofSeq
        if definitions[name].IsNone then None
        else
            let missing = [ for name in reached do if not (declared.ContainsKey name) then yield name ]
            for group in Graphs.groups missing (uses >> Seq.filter (declared.ContainsKey >> not)) do
                for s in Structs.declare [ for name in group -> definitions[name].Value ] declared do declared[s.Name] <- s
            Some declared[name]

    /// A type with the type parameters of a function, if its structs exist.
    let resolved (parameters: Var list) (t: ClrType) : ForeignType option =
        let rec written (t: ClrType) =
            match t with
            | Known t -> Value t
            | Parameter i -> Generic parameters[i].Name
            | Defined(name, []) -> Value declared[name].Type
            | Defined(name, arguments) -> ForeignTypes.applied declared[name].Type (List.map written arguments)
            | Instance(generic', arguments) -> ForeignTypes.applied generic' (List.map written arguments)
        if mentioned t |> List.map declare |> List.forall Option.isSome then Some(written t) else None

    /// Why a type that a region mentions has no .NET type, or why it cannot call a function, if that is so.
    member _.Reason(name: string) : string option =
        match reasons.TryGetValue name with
        | true, reason -> Some reason
        | _ -> None

    /// The assemblies of the structs that have been declared.
    member _.Paths : string list = [ for s in declared.Values -> s.Path ] |> List.distinct

    /// The internal names of the types that have a struct, which a region can name. They include the cases of the unions
    /// that the region sees, although the module may not import them.
    member _.Names : string list = List.ofSeq declared.Keys

    /// Declares the struct of a type that a region mentions, if it has one.
    member _.Declare(d: Def) : unit =
        if d.IsNominal || isUnion d then
            applied Both d.Params d [ for v in d.Params -> TVar v ] |> ignore
            if definitions.ContainsKey d.Name then declare d.Name |> ignore

    /// The .NET signature with which a region can call a function, if it can.
    member _.Function(name: string, t: Ty) : ImportedFunction option =
        let refuse reason =
            reasons[name] <- reason
            None
        match algebra.Members t with
        | [ FunctionType(bound, [ a ]) ] when a.Needs.Variables |> Set.forall (fun v -> List.contains v bound) ->
            let needVariables = a.Needs.Variables
            // A region calls a function that needs '..N' without services, so N is empty.
            let close (t: Ty) =
                match algebra.Members t with
                | [ FunctionType([], [ s ]) ] when
                    s.Needs.Services.IsEmpty && Set.isSubset s.Needs.Variables needVariables
                    ->
                    FunctionType([], [ { s with Needs = noNeed } ])
                | _ -> t
            let foreignType typeOf direction (t: Ty) = typeOf direction bound (close t) |> Option.bind (resolved bound)
            match algebra.Members a.Input with
            | [ Con(None, keys, parts) ] when keys |> List.forall (function KPos _ -> true | _ -> false) ->
                let received =
                    [ for t in parts @ List.map snd a.Needs.Services -> t, foreignType value ToI t ]
                let returned = foreignType result FromI a.Output
                match received @ [ a.Output, returned ] |> List.tryFind (snd >> Option.isNone) with
                | Some(t, _) when (algebra.Members t).Length > 1 && becauseOf t = "" ->
                    refuse $"its type has the union {algebra.Show t}, which has no name that the region can see"
                | Some(t, _) -> refuse $"its type has {algebra.Show t}, which has no .NET type{becauseOf t}"
                | None ->
                    Some
                        { Name = name
                          Generics = [ for v in bound do if not (needVariables.Contains v) then yield v.Name ]
                          Parameters = List.choose snd received
                          Result = returned.Value
                          Needs = a.Needs.Services.Length }
            | _ -> refuse "it takes labels"
        | [ FunctionType _ ] -> refuse "it has several branches or needs that it does not say"
        | _ -> refuse "it is not a function"
