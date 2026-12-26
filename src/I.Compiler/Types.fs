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
      mutable Written: Key list
      /// The file of the module that keeps the keys of the type to itself, or -1 [3.14].
      mutable Hidden: int }

    static member Create(name, parameters) =
        { Id = Id.next (); Name = name; Params = parameters; Captured = 0; IsNominal = false; Body = None; Written = []; Hidden = -1 }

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
    /// The values without functions and .NET objects in them: 'Data' [4.1].
    | Data
    /// Int, Float, or String.
    | Atom of string
    /// The type that holds exactly the value of a literal [4.1].
    | Constant of Lit
    /// A .NET type [6.3].
    | Foreign of string
    /// A set: the constructor (none for a plain set), the sorted keys, and the type of each element.
    | Con of Def option * Key list * Ty list
    /// A plain set with these keys and any number of others: further positions, each in 'positions', and further labels,
    /// each in 'labels', or in a type of its own if it is one of 'optional'. 'Never' says that there are none. 'openSet'
    /// makes them, so that at least one of these types has values, and equal types are written alike.
    | Open of Key list * Ty list * positions: Ty * labels: Ty * optional: (string * Ty) list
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
    /// The .NET type of the values that are bytes, the only one whose values are data.
    let bytesName = nonNull typeof<I.Runtime.Bytes>.FullName
    let unitType = Con(None, [], [])
    let noNeed = { Services = []; Variables = Set.empty }
    let needOf (services: seq<Def * Ty>) (variables: Set<Var>) =
        { Services = services |> Seq.sortBy fst |> List.ofSeq; Variables = variables }
    let plainSet keys parts = Con(None, keys, parts)
    /// A set with these keys, any number of further positions in 'positions', and of further labels in 'labels', where those
    /// of 'optional' have types of their own. The first type of a label counts.
    let openSet (keys: Key list) (parts: Ty list) (positions: Ty) (labels: Ty) (optional: (string * Ty) list) =
        let optional =
            optional
            |> List.distinctBy fst
            |> List.filter (fun (label, t) -> t <> labels && not (List.contains (KLab label) keys))
            |> List.sortBy fst
        if positions = never && labels = never && optional.IsEmpty then Con(None, keys, parts)
        else Open(keys, parts, positions, labels, optional)

    /// The values that are in each type of 'inside' and in no type of 'outside'.
    let whereOf (inside: Ty list) (outside: Ty list) =
        match inside, outside with
        | [ one ], [] -> one
        | _ -> Where(inside, outside)

    let positionCount (keys: Key list) = keys |> List.sumBy (function KPos _ -> 1 | KLab _ -> 0)
    let labelsOf (keys: Key list) = keys |> List.choose (function KLab l -> Some l | KPos _ -> None)

    /// The keys of a set with 'count' positions and these labels.
    let keysOf (count: int) (labels: string list) : Key list = [ for i in 0 .. count - 1 -> KPos i ] @ List.map KLab labels

    /// The labels of a member that have types of their own, and that a set can lack.
    let optionalOf (member': Ty) : (string * Ty) list =
        match member' with
        | Open(_, _, _, _, optional) -> optional
        | _ -> []

    /// The type of a position or a label that a member allows and does not ask for. The label "" stands for all those that
    /// the member does not name.
    let furtherAt (key: Key) (member': Ty) : Ty =
        match member', key with
        | Open(_, _, positions, _, _), KPos _ -> positions
        | Open(_, _, _, labels, optional), KLab label ->
            optional |> List.tryPick (fun (own, t) -> if own = label then Some t else None) |> Option.defaultValue labels
        | _ -> never

    /// The type of a set member at a key, if every value of the member has the key.
    let partAt (key: Key) (member': Ty) : Ty option =
        let at keys parts = List.tryFindIndex ((=) key) keys |> Option.map (fun i -> List.item i parts)
        match member' with
        | Con(_, keys, parts)
        | Open(keys, parts, _, _, _) -> at keys parts
        | _ -> None

    /// The type of a set member at a key that it has, or can have as one of the others.
    let typeAt (key: Key) (member': Ty) : Ty = partAt key member' |> Option.defaultWith (fun () -> furtherAt key member')

    /// The types of a plain set member at these keys, if it has values with exactly them.
    let partsAt (keys: Key list) (member': Ty) : Ty list option =
        match member' with
        | Con(None, own, parts) when own = keys -> Some parts
        | Open(own, parts, _, _, _) when own |> List.forall (fun key -> List.contains key keys) ->
            let own = dict (List.zip own parts)
            let types = keys |> List.map (fun key -> match own.TryGetValue key with | true, t -> t | _ -> furtherAt key member')
            if keys |> List.exists (fun key -> not (own.ContainsKey key) && furtherAt key member' = never) then None else Some types
        | _ -> None

    /// The types of the positions of a set member from 'first' on.
    let positionsFrom (first: int) (member': Ty) : Ty list =
        let from keys parts =
            [ for k, t in List.zip keys parts do
                  match k with
                  | KPos i when i >= first -> yield t
                  | _ -> () ]
        match member' with
        | Con(_, keys, parts) -> from keys parts
        | Open(keys, parts, positions, _, _) -> from keys parts @ [ positions ]
        | _ -> []

    /// The labels of a set member other than these: those that every set has, those with types of their own, and the type of
    /// all others.
    let labelsBeside (labels: string list) (member': Ty) : (string * Ty) list * (string * Ty) list * Ty =
        let beside = List.filter (fun (label, _) -> not (List.contains label labels))
        match member' with
        | Con(_, keys, parts)
        | Open(keys, parts, _, _, _) ->
            beside [ for key, t in List.zip keys parts do match key with KLab label -> yield label, t | KPos _ -> () ],
            beside (optionalOf member'),
            furtherAt (KLab "") member'
        | _ -> [], [], never

    /// Places the keys of a set at the keys that a set pattern, or the input of a function type, takes [4.16]: a label
    /// goes to the key that it is, or else to the position that it names, and the positions fill, in order, the
    /// positions that are left. 'others' says what happens with the keys that are left over. Returns each key of the set
    /// with the key that receives it, or None if the set is not taken.
    let arrange (parameters: Parameter list) (wanted: Key list) (others: Others<unit>) (given: Key list) =
        let count = positionCount wanted
        let named (label: string) =
            if List.contains (KLab label) wanted then Some(KLab label)
            else
                parameters
                |> List.tryPick (fun p ->
                    match p.Key with
                    | KPos i when i < count && p.Name = Some label -> Some p.Key
                    | _ -> None)
                |> Option.orElse (if others.Labels.IsSome then Some(KLab label) else None)
        let labels = [ for label in labelsOf given -> label, named label ]
        let taken = set [ for _, target in labels do yield! Option.toList target ]
        let free = [| for i in 0 .. count - 1 do if not (taken.Contains(KPos i)) then yield KPos i |]
        let positions = positionCount given
        let filled = [ for i in 0 .. positions - 1 -> if i < free.Length then Some free[i] elif others.Positions.IsSome then Some(KPos(count + i - free.Length)) else None ]
        let received = Set.union taken (set [ for target in filled do yield! Option.toList target ])
        let optional key = parameters |> List.exists (fun p -> p.Key = key && p.Optional)
        let complete = wanted |> List.forall (fun key -> received.Contains key || optional key)
        let ignored = List.exists Option.isNone filled || labels |> List.exists (snd >> Option.isNone)
        if not complete || ignored && not others.Any then None
        else
            Some(
                [ for key in given ->
                    match key with
                    | KPos i -> key, filled[i]
                    | KLab label -> key, labels |> List.find (fst >> (=) label) |> snd ]
            )

    /// The sets of a type that are taken in the same way, told apart by their keys.
    type Case =
        { Keys: Key list
          /// The key that receives each key, if one does.
          Targets: Key option list
          /// The labels that a set can have or lack, each with the key that receives it.
          Optional: (string * Key) list
          /// The labels that no set has, because its value would go where another one is.
          Absent: string list
          /// Whether the sets can have further positions, and other labels.
          Positions: bool
          Labels: bool }

    /// How the sets of a plain set type, or those of a constructor, are taken.
    let casesOf (parameters: Parameter list) (wanted: Key list) (others: Others<unit>) (given: Ty) : Case list =
        match given with
        | Con(_, keys, _) ->
            [ for placed in arrange parameters wanted others keys |> Option.toList ->
                  { Keys = keys; Targets = List.map snd placed; Optional = []; Absent = []; Positions = false; Labels = false } ]
        | Open(keys, _, positions, labels, _) ->
            let own = labelsOf keys
            let count = positionCount wanted
            let isOptional key = parameters |> List.exists (fun p -> p.Key = key && p.Optional)
            let canHave label = List.contains label own || furtherAt (KLab label) given <> never
            let nameOf i = parameters |> List.tryPick (fun p -> if p.Key = KPos i then p.Name else None) |> Option.filter (fun name -> not (List.contains (KLab name) wanted))
            let target (label: string) =
                if List.contains (KLab label) wanted then Some(KLab label)
                else
                    match List.tryFind (fun i -> nameOf i = Some label) [ 0 .. count - 1 ] with
                    | Some i -> Some(KPos i)
                    | None -> if others.Labels.IsSome then Some(KLab label) else None
            let certain, optional = labelsOf wanted |> List.except own |> List.partition (fun label -> not (isOptional (KLab label)))
            /// The ways in which the positions from 'i' on receive their values, if 'left' positions of the set are left: from
            /// one of them, and otherwise from a label with the name of the position.
            let rec fill (i: int) (left: int) : Case list =
                if i = count then
                    if left > 0 && not (others.Any || others.Positions.IsSome) then []
                    else
                        [ { Keys = []
                            Targets = [ for n in 0 .. left - 1 -> if others.Positions.IsSome then Some(KPos(count + n)) else None ]
                            Optional = []
                            Absent = []
                            Positions = false
                            Labels = false } ]
                else
                    match nameOf i with
                    | Some name when List.contains name own -> fill (i + 1) left
                    | name ->
                        let name = Option.filter canHave name
                        let byName = [ for name in Option.toList name do for c in fill (i + 1) left -> { c with Keys = KLab name :: c.Keys } ]
                        if left > 0 then
                            [ for c in fill (i + 1) (left - 1) -> { c with Targets = Some(KPos i) :: c.Targets; Absent = Option.toList name @ c.Absent } ]
                            @ byName
                        elif not (isOptional (KPos i)) then byName
                        else [ for c in fill (i + 1) 0 -> { c with Optional = [ for name in Option.toList name -> name, KPos i ] @ c.Optional } ]
            if not (List.forall canHave certain) || not others.Any && List.exists (target >> Option.isNone) own then []
            else
                let least = positionCount keys
                // From this number of positions on, every number is taken alike.
                let most = if positions = never then least else max least count + 1
                [ for number in least..most do
                      for c in fill 0 number ->
                          let labeled = own @ certain @ labelsOf c.Keys |> List.sort
                          { c with
                              Keys = keysOf number labeled
                              Targets = c.Targets @ List.map target labeled
                              Optional = [ for label in optional do if canHave label then yield label, KLab label ] @ c.Optional
                              Positions = positions <> never && number = most
                              Labels = labels <> never && (others.Any || others.Labels.IsSome) } ]
        | _ -> []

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
        | Data
        | Atom _
        | Constant _
        | Foreign _ -> Set.empty
        | ArrayOf x -> typeVars x
        | Union xs
        | App(_, xs)
        | Con(_, _, xs) -> xs |> List.fold (fun acc x -> Set.union acc (typeVars x)) Set.empty
        | Where(inside, outside) -> inside @ outside |> List.fold (fun acc x -> Set.union acc (typeVars x)) Set.empty
        | Open(_, xs, positions, labels, optional) -> positions :: labels :: List.map snd optional @ xs |> List.fold (fun acc x -> Set.union acc (typeVars x)) Set.empty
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

module Graphs =
    /// Groups nodes that use each other (Tarjan). A group follows the groups that it uses.
    let groups (nodes: 'a list) (edges: 'a -> 'a seq) : 'a list list =
        let index = Dictionary<'a, int>()
        let low = Dictionary<'a, int>()
        let stack = Stack<'a>()
        let result = List<'a list>()
        let rec go v =
            index[v] <- index.Count
            low[v] <- index[v]
            stack.Push v
            for w in Seq.sort (edges v) do
                if not (index.ContainsKey w) then
                    go w
                    low[v] <- min low[v] low[w]
                elif stack.Contains w then low[v] <- min low[v] index[w]
            if low[v] = index[v] then
                let group = List<'a>()
                while group.Count = 0 || group[group.Count - 1] <> v do
                    group.Add(stack.Pop())
                result.Add(group |> Seq.sort |> List.ofSeq)
        for v in nodes do
            if not (index.ContainsKey v) then go v
        List.ofSeq result
