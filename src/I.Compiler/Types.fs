// SPDX-License-Identifier: GPL-3.0-or-later

/// Section 4 of SPEC.md: what a type consists of.
namespace I.Compiler

open System.Collections.Generic
open System.Threading

module private Id =
    let mutable private counter = 0
    let next () = Interlocked.Increment &counter

/// A type definition. Two definitions are different types even if their names are equal.
[<CustomEquality; CustomComparison>]
type Def =
    { Id: int
      Name: string
      mutable Params: Var list
      /// The number of leading parameters that come from enclosing functions. Uses of the name supply them.
      mutable Captured: int
      /// The right side is a set type, so the definition creates a new type and a constructor [4.2].
      mutable IsNominal: bool
      mutable Body: Ty option
      /// The keys of a nominal type in the order of the definition. 'Body' has them sorted.
      mutable Written: Key list }

    static member Create(name, parameters) =
        { Id = Id.next (); Name = name; Params = parameters; Captured = 0; IsNominal = false; Body = None; Written = [] }

    override x.Equals y =
        match y with
        | :? Def as d -> d.Id = x.Id
        | _ -> false

    override x.GetHashCode() = x.Id

    interface System.IComparable with
        member x.CompareTo y =
            match y with
            | :? Def as d ->
                match System.String.CompareOrdinal(x.Name, d.Name) with
                | 0 -> compare x.Id d.Id
                | c -> c
            | _ -> invalidArg "y" "The value is not a type definition."

and VarKind =
    | TypeKind
    | NeedKind

/// A type parameter.
and [<CustomEquality; CustomComparison>] Var =
    { Id: int
      Name: string
      /// The variable is being solved [4.10].
      Flexible: bool
      /// The compiler added the parameter to the type of a function of a region. No code declares it.
      Added: bool
      /// A parameter is used either as a type or as a set of requirements [4.6].
      mutable Kind: VarKind option
      /// The services that a set of requirements cannot contain [4.6]. 'Study' finds them.
      mutable Lacks: Set<Def> }

    static member Create name =
        { Id = Id.next (); Name = name; Flexible = false; Added = false; Kind = None; Lacks = Set.empty }

    member x.Instantiate() = { x with Id = Id.next (); Flexible = true }

    override x.Equals y =
        match y with
        | :? Var as v -> v.Id = x.Id
        | _ -> false

    override x.GetHashCode() = x.Id

    interface System.IComparable with
        member x.CompareTo y =
            match y with
            | :? Var as v -> compare x.Id v.Id
            | _ -> invalidArg "y" "The value is not a type parameter."

and Ty =
    /// Every value [4.1].
    | Top
    /// Int, Float, or String.
    | Atom of string
    /// The type that holds exactly the value of a literal [4.1].
    | Constant of Lit
    /// A .NET type [6.3].
    | Foreign of string
    /// A set: the constructor (none for a plain set), the sorted keys, and the type of each element.
    | Con of Def option * Key list * Ty list
    /// A plain set with these keys and any number of further positions, each in the last type, which is not empty.
    | Variadic of Key list * Ty list * Ty
    /// A named type with arguments, not yet expanded.
    | App of Def * Ty list
    | ArrayOf of Ty
    | Union of Ty list
    /// The values that are in each type of 'inside' and in no type of 'outside': 'A & B' and 'A - B' [4.1].
    | Where of inside: Ty list * outside: Ty list
    | FunctionType of Var list * Signature list
    | TVar of Var
    /// The argument of a name for a parameter that stands for needs [4.6]. It occurs only among the arguments of 'App'.
    | Row of Need

/// One branch of a function type. 'Input' is the set type with every key; 'Parameters' says which of its positions
/// have names and which of its keys can be left out [4.16].
and Signature =
    { Input: Ty
      Needs: Need
      Output: Ty
      Parameters: Parameter list }

/// A key that a set can give by another route than the key itself.
and Parameter =
    { Key: Key
      /// The name of a position.
      Name: string option
      Optional: bool }

/// Services, sorted by definition, plus requirement parameters.
and Need =
    { Services: (Def * Ty) list
      Variables: Set<Var> }

/// The value of a type parameter.
type Argument =
    | TypeArgument of Ty
    | NeedArgument of Need

[<AutoOpen>]
module TypeConstructors =
    let tInt = Atom "Int"
    let tFloat = Atom "Float"
    let tString = Atom "String"

    /// The base type that holds the value of a literal.
    let baseOf (literal: Lit) =
        match literal with
        | LInt _ -> "Int"
        | LFloat _ -> "Float"
        | LStr _ -> "String"
    let never = Union []
    let unitType = Con(None, [], [])
    let noNeed = { Services = []; Variables = Set.empty }
    let needOf (services: seq<Def * Ty>) (variables: Set<Var>) =
        { Services = services |> Seq.sortBy fst |> List.ofSeq; Variables = variables }
    let plainSet keys parts = Con(None, keys, parts)
    /// A set with these keys and any number of further positions in 'element'.
    let variadicSet keys parts element =
        if element = never then Con(None, keys, parts) else Variadic(keys, parts, element)

    /// The values that are in each type of 'inside' and in no type of 'outside'.
    let whereOf (inside: Ty list) (outside: Ty list) =
        match inside, outside with
        | [ one ], [] -> one
        | _ -> Where(inside, outside)

    let positionCount (keys: Key list) = keys |> List.sumBy (function KPos _ -> 1 | KLab _ -> 0)
    let labelsOf (keys: Key list) = keys |> List.choose (function KLab l -> Some l | KPos _ -> None)

    /// The set type with 'count' positions that a variadic type includes [4.1].
    let expand (keys: Key list) (parts: Ty list) (element: Ty) (count: int) : Key list * Ty list =
        let fixedCount = positionCount keys
        let positions, labels = List.splitAt fixedCount parts
        [ for i in 0 .. count - 1 -> KPos i ] @ List.skip fixedCount keys,
        positions @ List.replicate (count - fixedCount) element @ labels

    /// The types of a plain set member at these keys, if it has values with exactly them.
    let partsAt (keys: Key list) (member': Ty) : Ty list option =
        match member' with
        | Con(None, own, parts) when own = keys -> Some parts
        | Variadic(own, parts, element) when positionCount keys >= positionCount own && labelsOf keys = labelsOf own ->
            Some(snd (expand own parts element (positionCount keys)))
        | _ -> None

    /// The type of a set member at a key, if every value of the member has the key.
    let partAt (key: Key) (member': Ty) : Ty option =
        let at keys parts = List.tryFindIndex ((=) key) keys |> Option.map (fun i -> List.item i parts)
        match member' with
        | Con(_, keys, parts)
        | Variadic(keys, parts, _) -> at keys parts
        | _ -> None

    /// The type of a set member at a key that it has, or can have as a further position.
    let typeAt (key: Key) (member': Ty) : Ty =
        match partAt key member', member' with
        | Some t, _ -> t
        | None, Variadic(_, _, element) -> element
        | _ -> never

    /// The types of the positions of a set member from 'first' on.
    let positionsFrom (first: int) (member': Ty) : Ty list =
        let from keys parts =
            [ for k, t in List.zip keys parts do
                  match k with
                  | KPos i when i >= first -> yield t
                  | _ -> () ]
        match member' with
        | Con(_, keys, parts) -> from keys parts
        | Variadic(keys, parts, element) -> from keys parts @ [ element ]
        | _ -> []

    /// Places the keys of a set at the keys that a set pattern, or the input of a function type, takes [4.16]: a label
    /// goes to the key that it is, or else to the position that it names, and the positions fill, in order, the
    /// positions that are left. 'rest' takes further positions, and 'more' ignores what is not taken. Returns each key
    /// of the set with the key that receives it, or None if the set is not taken.
    let arrange (parameters: Parameter list) (wanted: Key list) (rest: bool) (more: bool) (given: Key list) =
        let count = positionCount wanted
        let named (label: string) =
            if List.contains (KLab label) wanted then Some(KLab label)
            else
                parameters
                |> List.tryPick (fun p ->
                    match p.Key with
                    | KPos i when i < count && p.Name = Some label -> Some p.Key
                    | _ -> None)
        let labels = [ for label in labelsOf given -> label, named label ]
        let taken = set [ for _, target in labels do yield! Option.toList target ]
        let free = [| for i in 0 .. count - 1 do if not (taken.Contains(KPos i)) then yield KPos i |]
        let positions = positionCount given
        let filled = [ for i in 0 .. positions - 1 -> if i < free.Length then Some free[i] elif rest then Some(KPos(count + i - free.Length)) else None ]
        let received = Set.union taken (set [ for target in filled do yield! Option.toList target ])
        let optional key = parameters |> List.exists (fun p -> p.Key = key && p.Optional)
        let complete = wanted |> List.forall (fun key -> received.Contains key || optional key)
        let ignored = List.exists Option.isNone filled || labels |> List.exists (snd >> Option.isNone)
        if not complete || (ignored && not more) then None
        else
            Some(
                [ for key in given ->
                    match key with
                    | KPos i -> key, filled[i]
                    | KLab label -> key, labels |> List.find (fst >> (=) label) |> snd ]
            )

    let rec typeVars (t: Ty) : Set<Var> =
        match t with
        | TVar v -> Set.singleton v
        | FunctionType(bound, arrows) ->
            let inner =
                arrows
                |> List.map (fun a -> Set.unionMany [ typeVars a.Input; needVars a.Needs; typeVars a.Output ])
                |> Set.unionMany
            Set.difference inner (Set.ofList bound)
        | Top
        | Atom _
        | Constant _
        | Foreign _ -> Set.empty
        | ArrayOf x -> typeVars x
        | Union xs
        | App(_, xs)
        | Con(_, _, xs) -> xs |> List.fold (fun acc x -> Set.union acc (typeVars x)) Set.empty
        | Where(inside, outside) -> inside @ outside |> List.fold (fun acc x -> Set.union acc (typeVars x)) Set.empty
        | Variadic(_, xs, element) -> xs |> List.fold (fun acc x -> Set.union acc (typeVars x)) (typeVars element)
        | Row need -> needVars need

    and needVars (n: Need) =
        n.Services |> List.fold (fun acc (_, t) -> Set.union acc (typeVars t)) n.Variables

    /// The argument that an argument of 'App' stands for.
    let argumentOf (t: Ty) =
        match t with
        | Row need -> NeedArgument need
        | t -> TypeArgument t

    /// A definition with its own parameters for arguments.
    let applied (d: Def) =
        App(
            d,
            [ for v in d.Params ->
                  if v.Kind = Some NeedKind then Row { Services = []; Variables = Set.singleton v } else TVar v ]
        )

    /// What the values of a member of a type are, without the values that it does not have and without what is not known: 'Int'
    /// for 'Int - 0' and for 'A & Int'.
    let kindOf (member': Ty) =
        let isOpaque t = match t with Top | TVar _ | Foreign _ -> true | _ -> false
        match member' with
        | Where(inside, _) -> List.tryFind (isOpaque >> not) inside |> Option.defaultValue inside.Head
        | t -> t

    let hasFlexible t = typeVars t |> Set.exists (fun v -> v.Flexible)
    let needHasFlexible n = needVars n |> Set.exists (fun v -> v.Flexible)
