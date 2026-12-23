// SPDX-License-Identifier: GPL-3.0-or-later

/// Section 4 of SPEC.md: types as sets of values, "fits", "separable", functions, and type arguments.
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
      /// A parameter is used either as a type or as a set of requirements [4.6].
      mutable Kind: VarKind option
      /// The services that a set of requirements cannot contain [4.6].
      mutable Lacks: Set<Def> }

    static member Create name =
        { Id = Id.next (); Name = name; Flexible = false; Kind = None; Lacks = Set.empty }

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
    | FunctionType of Var list * Signature list
    | TVar of Var

and Signature = { Input: Ty; Needs: Need; Output: Ty }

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
        | Variadic(_, xs, element) -> xs |> List.fold (fun acc x -> Set.union acc (typeVars x)) (typeVars element)

    and needVars (n: Need) =
        n.Services |> List.fold (fun acc (_, t) -> Set.union acc (typeVars t)) n.Variables

    let hasFlexible t = typeVars t |> Set.exists (fun v -> v.Flexible)
    let needHasFlexible n = needVars n |> Set.exists (fun v -> v.Flexible)

/// The operations on types. An instance caches results, so use one instance for one compilation.
type Algebra(holds: string -> Ty -> bool) =
    let proven = HashSet<struct (Ty * Ty)>()
    let refuted = HashSet<struct (Ty * Ty)>()

    member x.Subst (m: Map<Var, Argument>) (t: Ty) : Ty =
        if m.IsEmpty || not (typeVars t |> Set.exists m.ContainsKey) then t
        else
            match t with
            | TVar v ->
                match m[v] with
                | TypeArgument r -> r
                | NeedArgument _ -> t
            | FunctionType(bound, arrows) -> FunctionType(bound, arrows |> List.map (x.SubstArrow m))
            | ArrayOf e -> ArrayOf(x.Subst m e)
            | Union xs ->
                Union(xs |> List.collect (fun y -> match x.Subst m y with Union zs -> zs | z -> [ z ]))
            | Con(d, keys, parts) -> Con(d, keys, parts |> List.map (x.Subst m))
            | Variadic(keys, parts, element) -> x.VariadicOf(keys, List.map (x.Subst m) parts, x.Subst m element)
            | App(d, arguments) -> App(d, arguments |> List.map (x.Subst m))
            | Top
            | Atom _
            | Constant _
            | Foreign _ -> t

    /// A set with these keys and any number of further positions in 'element'.
    member x.VariadicOf(keys: Key list, parts: Ty list, element: Ty) : Ty =
        if x.IsEmpty element then Con(None, keys, parts) else Variadic(keys, parts, element)

    member x.SubstNeed (m: Map<Var, Argument>) (n: Need) : Need =
        if m.IsEmpty then n
        else
            let services = n.Services |> List.map (fun (d, t) -> d, x.Subst m t)
            let kept = n.Variables |> Set.filter (m.ContainsKey >> not)
            n.Variables
            |> Set.fold (fun acc v ->
                match m.TryFind v with
                | Some(NeedArgument r) -> x.Merge(acc, r, None)
                | _ -> acc) (needOf services kept)

    member x.SubstArrow m (a: Signature) =
        { Input = x.Subst m a.Input
          Needs = x.SubstNeed m a.Needs
          Output = x.Subst m a.Output }

    /// Expands names and returns the members of a union [4.2].
    member x.Members(t: Ty) : Ty list =
        match t with
        | App(d, arguments) -> x.Members(x.Subst (Map.ofList (List.zip d.Params (List.map TypeArgument arguments))) d.Body.Value)
        | Union xs -> xs |> List.collect x.Members
        | _ -> [ t ]

    member x.IsEmpty(t: Ty) : bool = x.IsEmptyIn(t, Set.empty)

    member private x.IsEmptyIn(t: Ty, seen: Set<Ty>) : bool =                         // [4.1]
        if seen.Contains t then true
        else
            let seen = seen.Add t
            match t with
            | App _
            | Union _ -> x.Members t |> List.forall (fun m -> x.IsEmptyIn(m, seen))
            | Con(_, _, parts)
            | Variadic(_, parts, _) -> parts |> List.exists (fun p -> x.IsEmptyIn(p, seen))
            | _ -> false

    /// Whether the parameters occur only in sets and arrays, where a larger argument gives a larger type.
    member private x.Covariant(t: Ty, parameters: Set<Var>, seen: HashSet<Ty>) : bool =
        Set.intersect (typeVars t) parameters |> Set.isEmpty
        || not (seen.Add t)
        || match t with
           | TVar _ -> true
           | FunctionType _ -> false
           | ArrayOf e -> x.Covariant(e, parameters, seen)
           | Con(_, _, parts) -> parts |> List.forall (fun p -> x.Covariant(p, parameters, seen))
           | Variadic(_, parts, element) -> element :: parts |> List.forall (fun p -> x.Covariant(p, parameters, seen))
           | App _
           | Union _ -> x.Members t |> List.forall (fun m -> x.Covariant(m, parameters, seen))
           | Top
           | Atom _
           | Constant _
           | Foreign _ -> true

    /// The types that the keys of a constructed value can have when nothing is known about its type arguments [4.8].
    member x.Widest(d: Def) : Key list * Ty list =
        match d.Body with
        | Some(Con(_, keys, parts)) ->
            let parameters = Set.ofList d.Params
            let top = Map [ for v in d.Params -> v, TypeArgument Top ]
            keys,
            [ for part in parts -> if x.Covariant(part, parameters, HashSet()) then x.Subst top part else Top ]
        | _ -> invalidArg "d" "A constructed type has no set."

    /// Determines whether a value alone shows if it is in t [4.8].
    member x.IsTestable(t: Ty) : bool = x.IsTestableIn(t, HashSet())

    member private x.IsTestableIn(t: Ty, seen: HashSet<Ty>) : bool =
        not (seen.Add t)
        || x.Members t
           |> List.forall (fun m ->
               match m with
               | Top
               | Atom _
               | Constant _
               | Foreign _ -> true
               | ArrayOf e -> x.IsTestableIn(e, seen)
               | Con(None, _, parts) -> parts |> List.forall (fun p -> x.IsTestableIn(p, seen))
               | Variadic(_, parts, element) -> element :: parts |> List.forall (fun p -> x.IsTestableIn(p, seen))
               | Con(Some d, _, parts) ->
                   List.forall2 (fun widest part -> x.Fits(widest, part) || x.IsTestableIn(part, seen)) (snd (x.Widest d)) parts
               | TVar _
               | FunctionType _ -> x.IsEmpty m
               | App _
               | Union _ -> failwith "A member of a union is not expanded.")

    /// Determines whether two types may have a common value. Types that do not are separable [4.4].
    member x.Meets(a: Ty, b: Ty) : bool = x.MeetsIn(a, b, Set.empty)

    member private x.MeetsIn(a: Ty, b: Ty, seen: Set<Ty * Ty>) : bool =
        if seen.Contains((a, b)) then false
        else
            let seen = seen.Add((a, b))
            x.Members a |> List.exists (fun p ->
                not (x.IsEmpty p)
                && x.Members b |> List.exists (fun q ->
                    not (x.IsEmpty q)
                    && match p, q with
                       | TVar _, _
                       | _, TVar _
                       | Top, _
                       | _, Top -> true
                       | FunctionType _, FunctionType _
                       | ArrayOf _, ArrayOf _
                       // .NET types can be related by inheritance, so they are not separable.
                       | Foreign _, Foreign _ -> true
                       // Every i value is a .NET object, which a .NET type can hold.
                       | Foreign n, Constant l
                       | Constant l, Foreign n -> holds n (Atom(baseOf l))
                       | Foreign n, other
                       | other, Foreign n -> holds n other
                       | Atom m, Atom n -> m = n
                       | Constant l, Constant k -> l = k
                       | Constant l, Atom n
                       | Atom n, Constant l -> baseOf l = n
                       | Con(d, k, ps), Con(e, l, qs) ->
                           d = e && k = l && List.forall2 (fun r s -> x.MeetsIn(r, s, seen)) ps qs
                       | Variadic(k, ps, e), Variadic(l, qs, f) ->
                           let count = max (positionCount k) (positionCount l)
                           let keys, ps = expand k ps e count
                           let other, qs = expand l qs f count
                           keys = other && List.forall2 (fun r s -> x.MeetsIn(r, s, seen)) ps qs
                       | (Variadic _ as v), Con(None, keys, parts)
                       | Con(None, keys, parts), (Variadic _ as v) ->
                           match partsAt keys v with
                           | Some other -> List.forall2 (fun r s -> x.MeetsIn(r, s, seen)) parts other
                           | None -> false
                       | _ -> false))

    /// Determines whether every value of a is a value of b [4.3].
    member x.Fits(a: Ty, b: Ty) : bool = x.FitsIn(a, b, List())

    member private x.FitsIn(a: Ty, b: Ty, trail: List<struct (Ty * Ty)>) : bool =
        let normal =
            match b with
            | Union ms -> Union(ms |> List.distinct |> List.sort)
            | _ -> b
        let key = struct (a, normal)
        if a = b || proven.Contains key || trail.Contains key then true
        elif refuted.Contains key then false
        else
            let mark = trail.Count
            // Assume that the question holds. It does if no counterexample exists.
            trail.Add key
            if x.Members a |> List.forall (fun m -> x.IsEmpty m || x.MemberFits(m, x.Members b, trail)) then
                // Conclusions are final when the outermost question succeeds.
                if mark = 0 then
                    for k in trail do proven.Add k |> ignore
                true
            else
                // The assumption failed, so discard every conclusion that depends on it.
                trail.RemoveRange(mark, trail.Count - mark)
                refuted.Add key |> ignore
                false

    member private x.MemberFits(m: Ty, bs: Ty list, trail: List<struct (Ty * Ty)>) : bool =
        match m with
        | _ when List.contains Top bs -> true
        | Top -> false
        | Atom _
        | Foreign _
        | TVar _ -> List.contains m bs
        | Constant l -> List.contains m bs || List.contains (Atom(baseOf l)) bs
        | Con(d, keys, parts) ->
            let rows =
                bs |> List.choose (fun b ->
                    match b with
                    | Con(e, l, qs) when e = d && l = keys -> Some qs
                    | Variadic _ when d.IsNone -> partsAt keys b
                    | _ -> None)
            x.Covered(parts, rows, trail)
        // The numbers of positions up to the longest fixed part are checked one by one. Above it, the set must be
        // covered by variadic types that hold every further element.
        | Variadic(keys, parts, element) ->
            let tails =
                bs |> List.filter (function
                    | Variadic(own, _, other) -> labelsOf own = labelsOf keys && x.FitsIn(element, other, trail)
                    | _ -> false)
            let longest =
                tails |> List.fold (fun n t -> match t with Variadic(own, _, _) -> max n (positionCount own) | _ -> n)
                             (positionCount keys)
            let covered count (candidates: Ty list) =
                let own, values = expand keys parts element count
                x.Covered(values, List.choose (partsAt own) candidates, trail)
            not tails.IsEmpty
            && seq { positionCount keys .. longest - 1 } |> Seq.forall (fun count -> covered count bs)
            && covered longest tails
        | ArrayOf e -> bs |> List.exists (function ArrayOf f -> x.FitsIn(e, f, trail) | _ -> false)
        | FunctionType _ -> bs |> List.exists (function FunctionType _ as g -> x.FunctionFits(m, g, trail) | _ -> false) // [4.5]
        | App _
        | Union _ -> failwith "A member of a union is not expanded."

    /// For every assignment of rows to keys, some key is covered by the rows assigned to it [4.3].
    member private x.Covered(parts: Ty list, rows: Ty list list, trail) : bool =
        let parts = Array.ofList parts
        let rows =
            rows
            |> List.distinct
            |> List.filter (fun r -> Seq.forall2 (fun p q -> x.Meets(p, q)) parts r)
            |> Array.ofList
        let rec go i (assigned: Ty list[]) =
            Seq.exists2 (fun p (a: Ty list) -> not a.IsEmpty && x.FitsIn(p, Union a, trail)) parts assigned
            || i < rows.Length
               && seq { 0 .. parts.Length - 1 }
                  |> Seq.forall (fun k ->
                      let copy = Array.copy assigned
                      copy[k] <- copy[k] @ [ rows[i][k] ]
                      go (i + 1) copy)
        go 0 (Array.create parts.Length [])

    member private x.FunctionFits(f: Ty, g: Ty, trail) : bool =
        match g with
        | FunctionType(_, arrows) ->
            arrows |> List.forall (fun a ->
                match x.ApplyIn(f, a.Input, trail) with
                | Some(output, need) -> x.FitsIn(output, a.Output, trail) && x.NeedFitsIn(need, a.Needs, trail)
                | None -> false)
        | _ -> false

    /// Determines whether code that requires n can run where m is available [4.6].
    member x.NeedFits(n: Need, m: Need) = x.NeedFitsIn(n, m, List())

    member private x.NeedFitsIn(n: Need, m: Need, trail) =
        Set.isSubset n.Variables m.Variables
        && n.Services |> List.forall (fun (d, t) ->
            m.Services |> List.exists (fun (e, u) -> e = d && x.FitsIn(u, t, trail)))

    /// Joins types, dropping empty members and members that fit another member [4.1].
    member x.UnionOf(types: Ty list) : Ty = x.Join([], types)

    /// Adds types to the members of a union that this method made.
    member x.Extend(union: Ty, added: Ty) : Ty =
        match union with
        | Union members -> x.Join(members, [ added ])
        | one -> x.Join([ one ], [ added ])

    member private x.Join(normal: Ty list, types: Ty list) : Ty =
        let result = List<Ty>()
        // A literal fits only itself, its base type, and 'Any', so literals are compared by hashing.
        let constants = List<Lit>()
        let present = HashSet<Lit>()
        let todo = LinkedList<Ty>(types)
        for t in normal do
            match t with
            | Constant l ->
                constants.Add l
                present.Add l |> ignore
            | t -> result.Add t
        while todo.Count > 0 do
            let t = (nonNull todo.First).Value
            todo.RemoveFirst()
            match t with
            | Union inner ->
                for y in List.rev inner do todo.AddFirst y |> ignore
            | Constant l ->
                if present.Add l then constants.Add l
            | _ when x.IsEmpty t || result.Exists(fun o -> x.Fits(t, o)) -> ()
            | _ ->
                result.RemoveAll(fun o -> x.Fits(o, t)) |> ignore
                // Two plain set types that differ at only one key become one type.
                let merged =
                    match t with
                    | Con(None, keys, parts) ->
                        result
                        |> Seq.tryPick (fun o ->
                            match o with
                            | Con(None, other, otherParts) when other = keys ->
                                match
                                    List.zip otherParts parts
                                    |> List.indexed
                                    |> List.filter (fun (_, (p, q)) -> p <> q)
                                with
                                | [ index, (p, q) ] ->
                                    let joined = parts |> List.mapi (fun i part -> if i = index then x.UnionOf [ p; q ] else part)
                                    Some(o, Con(None, keys, joined))
                                | _ -> None
                            | _ -> None)
                    | _ -> None
                match merged with
                | Some(old, replacement) ->
                    result.Remove old |> ignore
                    todo.AddFirst replacement |> ignore
                | None -> result.Add t
        let absorbed (l: Lit) =
            result.Exists(fun o -> o = Top || o = Atom(baseOf l))
        let members = [ for l in constants do if not (absorbed l) then yield Constant l ] @ List.ofSeq result
        match members with
        | [ one ] -> one
        | members -> Union members

    /// The base types of the literals that stand alone in a type. A union of several literals of one base type was
    /// written or computed, so it is kept. 'all' replaces those too.
    member x.Widen(t: Ty, all: bool) : Ty =
        let widen t = x.Widen(t, all)
        match t with
        | Constant l -> Atom(baseOf l)
        | Union members ->
            let several =
                members
                |> List.choose (function Constant l -> Some(baseOf l) | _ -> None)
                |> List.countBy id
                |> List.filter (fun (_, count) -> count > 1)
                |> List.map fst
            x.UnionOf
                [ for m in members ->
                    match m with
                    | Constant l when not all && List.contains (baseOf l) several -> m
                    | m -> widen m ]
        | Con(d, keys, parts) -> Con(d, keys, List.map widen parts)
        | Variadic(keys, parts, element) -> x.VariadicOf(keys, List.map widen parts, widen element)
        | ArrayOf element -> ArrayOf(widen element)
        | App(d, arguments) -> App(d, List.map widen arguments)
        | Top
        | Atom _
        | Foreign _
        | TVar _
        | FunctionType _ -> t

    /// Returns a type whose values satisfy both types [4.6].
    member x.Both(a: Ty, b: Ty) : Ty =
        if x.Fits(a, b) then a
        elif x.Fits(b, a) then b
        else
            x.UnionOf [
                for p in x.Members a do
                    for q in x.Members b do
                        match p, q with
                        | Top, other
                        | other, Top -> yield other
                        | Constant l, Atom n when baseOf l = n -> yield p
                        | Atom n, Constant l when baseOf l = n -> yield q
                        | Constant l, Constant k when l = k -> yield p
                        | Con(d, k, ps), Con(e, l, qs) when d = e && k = l -> yield Con(d, k, List.map2 (fun r s -> x.Both(r, s)) ps qs)
                        | Variadic(k, ps, e), Variadic(l, qs, f) ->
                            let count = max (positionCount k) (positionCount l)
                            let keys, ps = expand k ps e count
                            let other, qs = expand l qs f count
                            if keys = other then
                                yield x.VariadicOf(keys, List.map2 (fun r s -> x.Both(r, s)) ps qs, x.Both(e, f))
                        | (Variadic _ as v), Con(None, keys, parts)
                        | Con(None, keys, parts), (Variadic _ as v) ->
                            match partsAt keys v with
                            | Some other -> yield Con(None, keys, List.map2 (fun r s -> x.Both(r, s)) parts other)
                            | None -> ()
                        | ArrayOf r, ArrayOf s -> yield ArrayOf(x.Both(r, s))
                        | FunctionType([], f), FunctionType([], g) -> yield FunctionType([], x.JoinArrows(f @ g))
                        | _ -> ()
            ]

    /// Combines branches that have equal requirements and output [4.5].
    member x.JoinArrows(arrows: Signature list) : Signature list =
        let result = List<Signature>()
        for a in arrows do
            match result.FindIndex(fun z -> z.Needs = a.Needs && z.Output = a.Output) with
            | -1 -> result.Add a
            | i -> result[i] <- { result[i] with Input = x.UnionOf [ result[i].Input; a.Input ] }
        List.ofSeq result

    /// Removes the branches of an inferred function that add nothing: another branch accepts all that they accept, and
    /// gives at least what they give.
    member x.Simplify(arrows: Signature list) : Signature list =
        let subsumes (b: Signature) (a: Signature) =
            x.Fits(a.Input, b.Input) && x.Fits(a.Output, b.Output) && x.NeedFits(a.Needs, b.Needs)
        let rec go (kept: Signature list) (rest: Signature list) =
            match rest with
            | [] -> List.rev kept
            | a :: rest ->
                if List.exists (fun b -> subsumes b a) kept || List.exists (fun b -> subsumes b a) rest then go kept rest
                else go (a :: kept) rest
        go [] arrows

    /// Combines two sets of requirements [4.6].
    member x.Merge(a: Need, b: Need, pos: Pos option) : Need =
        if b.Services.IsEmpty && b.Variables.IsEmpty then a
        else
            let services = Dictionary<Def, Ty>()
            for d, t in a.Services do services[d] <- t
            for d, t in b.Services do
                match services.TryGetValue d with
                | true, u ->
                    let joined = x.Both(u, t)
                    if x.IsEmpty joined then
                        raise (CompileError("4.6", $"The requirements for '{d.Name}' contradict each other.", pos))
                    services[d] <- joined
                | _ -> services[d] <- t
            needOf [ for pair in services -> pair.Key, pair.Value ] (Set.union a.Variables b.Variables)

    /// Applies a function type to an input. Returns None if the input is not accepted [4.5].
    member x.Apply(f: Ty, input: Ty) : (Ty * Need) option = x.ApplyIn(f, input, List())

    member private x.ApplyIn(f: Ty, input: Ty, trail: List<struct (Ty * Ty)>) : (Ty * Need) option =
        if x.IsEmpty input then Some(never, noNeed)
        else
            match f with
            | FunctionType(parameters, arrows) ->
                let arrows =
                    if parameters.IsEmpty then arrows
                    else
                        let bounds = Bounds(x, parameters, x.States(parameters, arrows))
                        let instances = arrows |> List.map bounds.Instantiate
                        for a in instances do
                            if x.Meets(input, a.Input) then bounds.Flow(input, a.Input)
                        let solution = bounds.All()
                        instances |> List.map (x.SubstArrow solution)
                if not (x.FitsIn(input, Union [ for a in arrows -> a.Input ], trail)) then None
                else
                    let chosen = arrows |> List.filter (fun a -> x.Meets(a.Input, input))
                    let need = chosen |> List.fold (fun acc a -> x.Merge(acc, a.Needs, None)) noNeed
                    Some(x.UnionOf [ for a in chosen -> a.Output ], need)
            | _ -> invalidArg "f" "The type is not a function type."

    member x.Same(a, b) = x.Fits(a, b) && x.Fits(b, a)

    /// The parameters that are state: functions in the inputs both receive values of them and return them [4.10].
    member x.States(parameters: Var list, arrows: Signature list) : Set<Var> =
        if parameters.IsEmpty then Set.empty
        else
            let seen = HashSet<struct (Ty * int)>()
            let received = HashSet<Var>()
            let returned = HashSet<Var>()
            // 'sign' is 0 outside functions, 1 for a value that a function returns, and -1 for one that it receives.
            let rec walk (t: Ty) (sign: int) =
                match t with
                | TVar v ->
                    if sign < 0 then received.Add v |> ignore
                    elif sign > 0 then returned.Add v |> ignore
                | FunctionType(_, inner) ->
                    let sign = if sign = 0 then 1 else sign
                    for a in inner do
                        walk a.Input -sign
                        walk a.Output sign
                        for _, service in a.Needs.Services do walk service -sign
                | ArrayOf e -> walk e sign
                | Union xs
                | Con(_, _, xs) -> for y in xs do walk y sign
                | Variadic(_, xs, element) -> for y in element :: xs do walk y sign
                | App _ -> if seen.Add(struct (t, sign)) then for m in x.Members t do walk m sign
                | Top
                | Atom _
                | Constant _
                | Foreign _ -> ()
            for a in arrows do walk a.Input 0
            parameters |> List.filter (fun v -> received.Contains v && returned.Contains v) |> Set.ofList

    // ---- display ----

    member x.Show(t: Ty) : string = x.ShowIn(t, true)

    member private x.ShowIn(t: Ty, top: bool) : string =
        let element key (text: string) =
            match key with
            | KLab l -> $"{l} = {text}"
            | KPos _ -> text
        match t with
        | Top -> "Any"
        | Atom name
        | Foreign name -> name
        // As i source writes it.
        | Constant(LInt n) -> I.Runtime.Runtime.Show(nonNull (box n))
        | Constant(LFloat f) -> I.Runtime.Runtime.Show(nonNull (box f))
        | Constant(LStr text) -> I.Runtime.Runtime.Show(nonNull (box text))
        | TVar v -> v.Name
        | ArrayOf e -> $"Array[{x.Show e}]"
        | App(d, []) -> d.Name
        | App(d, arguments) -> let list = arguments |> List.map x.Show |> String.concat ", " in $"{d.Name}[{list}]"
        | Union [] -> "Never"
        | Union xs ->
            let shown = xs |> List.map (fun y -> x.ShowIn(y, false))
            // A type with very many members, such as that of a table, is shortened.
            if shown.Length <= 12 then String.concat " | " shown
            else String.concat " | " (List.take 8 shown @ [ "..."; List.last shown ])
        | Variadic(keys, parts, rest) ->
            let shown = List.map2 (fun k p -> element k (x.Show p)) keys parts
            let positions, labels = List.splitAt (positionCount keys) shown
            let body = positions @ [ $"..{x.ShowIn(rest, false)}" ] @ labels |> String.concat ", "
            $"({body})"
        | Con(d, keys, parts) ->
            let body = List.map2 (fun k p -> element k (x.Show p)) keys parts |> String.concat ", "
            match d with
            | None -> $"({body})"
            | Some d ->
                // Write the constructor type as `Name(arguments)` when the arguments can be recovered.
                let bounds = Bounds(x, d.Params, Set.empty)
                let own = App(d, d.Params |> List.map TVar)
                let shape = (x.Members own).Head
                bounds.Flow(t, bounds.InstantiateType shape)
                let named =
                    try
                        let r = x.Subst (bounds.All()) (bounds.InstantiateType own)
                        if x.Same(r, t) then Some(x.Show r) else None
                    with CompileError _ -> None
                match named with
                | Some s -> s
                | None -> d.Name + "{" + body + "}"
        | FunctionType(parameters, arrows) ->
            let arrow a =
                let needs = if a.Needs = noNeed then "" else " <- " + x.ShowNeed a.Needs
                x.Show a.Input + needs + " -> " + x.ShowIn(a.Output, false)
            let text = arrows |> List.map arrow |> String.concat " & "
            let text =
                if parameters.IsEmpty then text
                else
                    let names = parameters |> List.map (fun v -> v.Name) |> String.concat ", "
                    $"[{names}]{text}"
            if top then text else "{ " + text + " }"

    member x.ShowNeed(n: Need) : string =
        let services = [ for _, t in n.Services -> x.Show t ]
        let variables = [ for v in n.Variables -> ".." + v.Name ] |> List.sort
        "(" + String.concat ", " (services @ variables) + ")"

/// The bounds of the type parameters that are being solved [4.10].
and Bounds(algebra: Algebra, parameters: Var list, states: Set<Var>) =
    let instances = parameters |> List.map (fun v -> v, v.Instantiate())
    let states = instances |> List.filter (fun (v, _) -> states.Contains v) |> List.map snd |> Set.ofList
    // Set when inference fails with the literal types of states, and when it does not converge with any.
    let mutable widenStates = false
    let mutable widenAll = false
    let lower = Dictionary<Var, Argument>()
    let upper = Dictionary<Var, List<Argument>>()

    let substitution =
        instances
        |> List.map (fun (v, f) ->
            v,
            if v.Kind = Some NeedKind then NeedArgument(needOf [] (Set.singleton f))
            else TypeArgument(TVar f))
        |> Map.ofList

    let flexible t =
        match t with
        | TVar v when v.Flexible -> Some v
        | _ -> None

    let addUpper v bound =
        match upper.TryGetValue v with
        | true, list -> list.Add bound
        | _ -> upper[v] <- List<Argument>([ bound ])

    let addLower (v: Var) (bound: Argument) =
        lower[v] <-
            match lower.TryGetValue v, bound with
            | (true, TypeArgument old), TypeArgument t -> TypeArgument(algebra.Extend(old, t))
            | (true, NeedArgument old), NeedArgument n -> NeedArgument(algebra.Merge(old, n, None))
            | _ -> bound

    let value (v: Var) : Argument =
        // A state takes the base type of the literal that starts it, when a written type allows that, and when
        // inference needs it. Otherwise the literal type is kept.
        let generalize (argument: Argument) =
            match argument with
            | TypeArgument t when widenAll -> TypeArgument(algebra.Widen(t, true))
            | TypeArgument t when states.Contains v ->
                let wide = algebra.Widen(t, false)
                let admits (bounds: List<Argument>) =
                    Seq.forall (function TypeArgument u -> algebra.Fits(wide, u) | _ -> true) bounds
                match upper.TryGetValue v with
                | true, bounds when admits bounds -> TypeArgument wide
                | true, _ -> argument
                | _ -> if widenStates then TypeArgument wide else argument
            | _ -> argument
        let result =
            match lower.TryGetValue v, upper.TryGetValue v with
            | (true, r), _ -> generalize r
            | _, (true, bounds) ->
                let below a b =
                    match a, b with
                    | TypeArgument p, TypeArgument q -> algebra.Fits(p, q)
                    | NeedArgument p, NeedArgument q -> algebra.NeedFits(p, q)
                    | _ -> false
                match Seq.tryFind (fun u -> Seq.forall (below u) bounds) bounds with
                | Some r -> r
                | None -> failHere "4.10" $"No type satisfies the constraints on '{v.Name}'."
            | _ -> if v.Kind = Some NeedKind then NeedArgument noNeed else TypeArgument never
        match result with
        | NeedArgument n ->
            for d in v.Lacks do
                if n.Services |> List.exists (fun (e, _) -> e = d) || n.Variables |> Set.exists (fun w -> not (w.Lacks.Contains d)) then
                    failHere "4.6" $"'..{v.Name}' cannot contain '{d.Name}'."
        | TypeArgument _ -> ()
        result

    member _.IsEmpty = instances.IsEmpty
    member _.Count = instances.Length
    member _.HasStates = not states.IsEmpty
    /// Gives states the base types of the literals that start them.
    member _.WidenStates() = widenStates <- true
    /// Gives up all literal types, for inference that does not converge with them.
    member _.WidenAll() = widenAll <- true
    member _.InstantiateType t = algebra.Subst substitution t
    member _.Instantiate(a: Signature) = algebra.SubstArrow substitution a

    /// Returns the arguments of the parameters that have a bound.
    member _.Known() : Map<Var, Argument> =
        instances
        |> List.choose (fun (_, f) -> if lower.ContainsKey f || upper.ContainsKey f then Some(f, value f) else None)
        |> Map.ofList

    member _.All() : Map<Var, Argument> = instances |> List.map (fun (_, f) -> f, value f) |> Map.ofList

    /// Makes a usable as b.
    member x.Flow(a: Ty, b: Ty) = x.FlowIn(a, b, Set.empty)

    member private x.FlowIn(a: Ty, b: Ty, seen: Set<Ty * Ty>) =
        if not (seen.Contains((a, b))) && (hasFlexible a || hasFlexible b) then
            let seen = seen.Add((a, b))
            match flexible b, flexible a with
            | Some v, _ -> addLower v (TypeArgument a)
            | None, Some v -> addUpper v (TypeArgument b)
            | None, None ->
                let targets = algebra.Members b
                let variables = targets |> List.choose flexible
                let concrete = targets |> List.filter (fun t -> (flexible t).IsNone)
                for m in algebra.Members a do
                    if not (algebra.IsEmpty m) then
                        match flexible m with
                        | Some v -> addUpper v (TypeArgument b)
                        | None ->
                            let similar =
                                concrete |> List.filter (fun t ->
                                    match m, t with
                                    | ArrayOf _, ArrayOf _
                                    | FunctionType _, FunctionType _ -> true
                                    | Atom p, Atom q
                                    | Foreign p, Foreign q -> p = q
                                    | Constant p, Atom q -> baseOf p = q
                                    | Constant p, Constant q -> p = q
                                    | Con(d, k, _), Con(e, l, _) -> d = e && k = l
                                    | Con(None, keys, _), Variadic _ -> (partsAt keys t).IsSome
                                    | Variadic(k, _, _), Variadic(l, _, _) -> labelsOf k = labelsOf l
                                    | _ -> false)
                            for t in similar do
                                match m, t with
                                | Con(_, _, ps), Con(_, _, qs) -> List.iter2 (fun p q -> x.FlowIn(p, q, seen)) ps qs
                                | Con(_, keys, ps), Variadic _ ->
                                    List.iter2 (fun p q -> x.FlowIn(p, q, seen)) ps (partsAt keys t).Value
                                | Variadic(k, ps, e), Variadic(l, qs, f) ->
                                    let count = max (positionCount k) (positionCount l)
                                    let _, ps = expand k ps e count
                                    let _, qs = expand l qs f count
                                    List.iter2 (fun p q -> x.FlowIn(p, q, seen)) ps qs
                                    x.FlowIn(e, f, seen)
                                | ArrayOf p, ArrayOf q -> x.FlowIn(p, q, seen)
                                | FunctionType _, FunctionType _ -> x.FlowFunction(m, t, seen)
                                | _ -> ()
                            if similar.IsEmpty then
                                match variables with
                                | [] -> ()
                                | [ v ] -> addLower v (TypeArgument m)
                                | _ -> failHere "4.10" "The value matches more than one type parameter."

    member private x.FlowFunction(f: Ty, g: Ty, seen) =
        match f, g with
        | FunctionType(parameters, arrows), FunctionType(_, targets) ->
            for target in targets do
                let candidates =
                    if not parameters.IsEmpty then
                        let input = algebra.Subst (x.Known()) target.Input
                        match algebra.Apply(f, input) with
                        | Some(output, need) when not (hasFlexible input) -> [ { Input = input; Needs = need; Output = output } ]
                        | _ -> []
                    else arrows |> List.filter (fun a -> algebra.Meets(a.Input, target.Input))
                for c in candidates do
                    x.FlowIn(target.Input, c.Input, seen)
                    x.FlowIn(c.Output, target.Output, seen)
                    let rows = target.Needs.Variables |> Set.toList |> List.filter (fun v -> v.Flexible)
                    for service, t in c.Needs.Services do
                        match target.Needs.Services |> List.tryFind (fun (d, _) -> d = service) with
                        | Some(_, u) -> x.FlowIn(u, t, seen)
                        | None ->
                            match rows with
                            | row :: _ -> addLower row (NeedArgument(needOf [ service, t ] Set.empty))
                            | [] -> ()
                    let extra = Set.difference c.Needs.Variables target.Needs.Variables
                    match rows with
                    | row :: _ when not extra.IsEmpty ->
                        addLower row (NeedArgument(needOf [] (extra |> Set.filter (fun v -> not v.Flexible))))
                    | _ -> ()
                    for v in c.Needs.Variables do
                        if v.Flexible then addUpper v (NeedArgument target.Needs)
        | _ -> ()
