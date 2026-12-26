// SPDX-License-Identifier: GPL-3.0-or-later

/// Section 4 of SPEC.md: "fits", "separable", functions, and type arguments.
namespace I.Compiler

open System.Collections.Generic

/// The values of one kind that an intersection or a difference leaves.
type private Cell =
    { /// What stands beside the kind, because nothing else says both: type parameters and .NET types, of whose values nothing
      /// is known.
      Beside: Ty list
      /// The set, the array, and so on that the values are, or 'Any'.
      Kind: Ty
      /// What the values are not. Others come in the reverse order.
      Literals: Set<Lit>
      Others: Ty list }

    member cell.With(t: Ty) = if List.contains t cell.Beside then cell else { cell with Beside = cell.Beside @ [ t ] }
    member cell.Outside : Ty list = List.rev cell.Others @ [ for l in cell.Literals -> Constant l ]

    member cell.Type : Ty =
        let saysNothing = cell.Kind = Top && not cell.Beside.IsEmpty || cell.Kind = Data && List.contains (Foreign bytesName) cell.Beside
        let inside = if saysNothing then cell.Beside else cell.Beside @ [ cell.Kind ]
        whereOf inside cell.Outside

/// The operations on types. An instance caches results, so use one instance for one compilation.
type Algebra(holds: string -> Ty -> bool) =
    let mutable emptiness : Emptiness | null = null
    /// The members of intersections and differences, and those that are being determined.
    let parts = Dictionary<Ty, Ty list>(Structure.comparer)
    let dividing = HashSet<Ty>(Structure.comparer)
    let recursive = Dictionary<Def, bool>(HashIdentity.Reference)

    /// Made at the first question, because it asks this object about names and functions.
    member private x.Emptiness : Emptiness =
        match emptiness with
        | null ->
            let made = Emptiness(x.Unfold, holds, fun functions g -> x.FunctionFits(functions, g))
            emptiness <- made
            made
        | made -> made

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
            | Open(keys, parts, positions, labels, optional) ->
                let optional = optional |> List.map (fun (label, t) -> label, x.Subst m t)
                openSet keys (List.map (x.Subst m) parts) (x.Subst m positions) (x.Subst m labels) optional
            | Where(inside, outside) -> Where(List.map (x.Subst m) inside, List.map (x.Subst m) outside)
            | App(d, arguments) -> App(d, arguments |> List.map (x.Subst m))
            | Row need -> Row(x.SubstNeed m need)
            | Top
            | Data
            | Atom _
            | Constant _
            | Foreign _ -> t

    /// The same as 'openSet', also for other types without values than 'Never'.
    member x.OpenOf(keys: Key list, parts: Ty list, positions: Ty, labels: Ty, optional: (string * Ty) list) : Ty =
        let orNever t = if x.Emptiness.IsSurelyEmpty t then never else t
        openSet keys parts (orNever positions) (orNever labels) (optional |> List.map (fun (label, t) -> label, orNever t))

    /// The sets of a case with these types at their keys and at the labels that they can lack. 'sets' says what else they have.
    member x.SetOf(case: Case, parts: Ty list, optional: Ty list, sets: Ty) : Ty =
        match sets with
        | Con(Some d, _, _) -> Con(Some d, case.Keys, parts)
        | _ ->
            let own = List.map2 (fun (label, _) t -> label, t) case.Optional optional @ [ for label in case.Absent -> label, never ]
            let further isTaken key = if isTaken then furtherAt key sets else never
            let others = if case.Labels then optionalOf sets else []
            x.OpenOf(case.Keys, parts, further case.Positions (KPos 0), further case.Labels (KLab ""), own @ others)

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
        { a with
            Input = x.Subst m a.Input
            Needs = x.SubstNeed m a.Needs
            Output = x.Subst m a.Output }

    /// The set types, with the keys of 'given', of the sets like 'given' that a branch takes [4.16].
    member x.Accepted(a: Signature, given: Ty) : Ty list =
        match kindOf given with
        | (Con _ | Open _) as given when not a.Parameters.IsEmpty ->
            [ for input in x.Members a.Input do
                  match input, given with
                  | (Con(None, wanted, _) | Open(wanted, _, _, _, _)), (Con(None, _, _) | Open _) ->
                      let takes key = if furtherAt key input = never then None else Some()
                      for case in casesOf a.Parameters wanted { Any = false; Positions = takes (KPos 0); Labels = takes (KLab "") } given do
                          let optional = [ for _, target in case.Optional -> typeAt target input ]
                          x.SetOf(case, [ for target in case.Targets -> typeAt target.Value input ], optional, input)
                  | (Con _ | Open _), _ -> ()
                  | _ -> input ]
        | _ -> [ a.Input ]

    /// The input of a branch as it takes sets with the keys of the members of 'given'.
    member x.InputFor(a: Signature, given: Ty) : Ty =
        if a.Parameters.IsEmpty then a.Input
        else x.UnionOf(x.Members given |> List.collect (fun m -> x.Accepted(a, m)))

    /// Whether a branch takes some value of 'given'.
    member x.Takes(a: Signature, given: Ty) : bool =
        x.Members given |> List.exists (fun m -> x.Accepted(a, m) |> List.exists (fun t -> x.Meets(t, m)))

    /// Whether 'a' takes every name and every key left out that 'b' does.
    member private _.Offers(a: Signature, b: Signature) =
        b.Parameters
        |> List.forall (fun p ->
            a.Parameters
            |> List.exists (fun q -> q.Key = p.Key && (p.Name.IsNone || q.Name = p.Name) && (not p.Optional || q.Optional)))

    /// Expands names and lists the members of a union as they are written.
    member private x.Unfold(t: Ty) : Ty list =
        match t with
        | App(d, arguments) -> x.Unfold(x.Subst (Map.ofList (List.zip d.Params (List.map argumentOf arguments))) d.Body.Value)
        | Union xs -> xs |> List.collect x.Unfold
        | _ -> [ t ]

    /// Expands names and returns the members of a union [4.2].
    member x.Members(t: Ty) : Ty list =
        x.Unfold t
        |> List.collect (function
            | Open(keys, parts, positions, labels, optional) -> [ x.OpenOf(keys, parts, positions, labels, optional) ]
            | Where(inside, outside) -> x.Parts(inside, outside)
            | m -> [ m ])

    /// What the values of a type are, as far as their use goes: the members, where 'Int' stands for 'Int - 0'.
    member x.Kinds(t: Ty) : Ty list = x.Members t |> List.map kindOf

    /// Whether the parameters occur only in sets and arrays, where a larger argument gives a larger type.
    member x.Covariant(t: Ty, parameters: Set<Var>, seen: HashSet<Ty>) : bool =
        Set.intersect (typeVars t) parameters |> Set.isEmpty
        || not (seen.Add t)
        || match t with
           | TVar _ -> true
           | FunctionType _
           | Row _ -> false
           | ArrayOf e -> x.Covariant(e, parameters, seen)
           | Con(_, _, parts) -> parts |> List.forall (fun p -> x.Covariant(p, parameters, seen))
           | Open(_, parts, positions, labels, optional) ->
               positions :: labels :: List.map snd optional @ parts |> List.forall (fun p -> x.Covariant(p, parameters, seen))
           | Where(inside, outside) ->
               inside |> List.forall (fun t -> x.Covariant(t, parameters, seen))
               && outside |> List.forall (fun t -> Set.intersect (typeVars t) parameters |> Set.isEmpty)
           | App _
           | Union _ -> x.Unfold t |> List.forall (fun m -> x.Covariant(m, parameters, seen))
           | Top
           | Data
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
               | Data
               | Atom _
               | Constant _
               | Foreign _ -> true
               | ArrayOf e -> x.IsTestableIn(e, seen)
               | Con(None, _, parts) -> parts |> List.forall (fun p -> x.IsTestableIn(p, seen))
               | Open(_, parts, positions, labels, optional) ->
                   positions :: labels :: List.map snd optional @ parts |> List.forall (fun p -> x.IsTestableIn(p, seen))
               | Con(Some d, _, parts) ->
                   List.forall2 (fun widest part -> x.Fits(widest, part) || x.IsTestableIn(part, seen)) (snd (x.Widest d)) parts
               | Where(inside, outside) -> inside @ outside |> List.forall (fun t -> x.IsTestableIn(t, seen))
               | TVar _
               | FunctionType _ -> x.IsEmpty m
               | App _
               | Union _
               | Row _ -> failwith "A member of a union is not expanded.")

    member x.IsEmpty(t: Ty) : bool = x.Emptiness.IsEmpty t

    /// Determines whether two types may have a common value. Types that do not are separable [4.4].
    member x.Meets(a: Ty, b: Ty) : bool = x.Emptiness.Meets(a, b)

    /// Determines whether every value of a is a value of b [4.3].
    member x.Fits(a: Ty, b: Ty) : bool = x.Emptiness.Fits(a, b)

    /// Whether every function that is in all of these function types is in g [4.5].
    member private x.FunctionFits(functions: Ty list, g: Ty) : bool =
        functions |> List.exists (fun f -> x.FunctionFits(f, g))
        || match functions with
           | _ :: _ :: _ when functions |> List.forall (function FunctionType([], _) -> true | _ -> false) ->
               let arrows = functions |> List.collect (function FunctionType(_, arrows) -> arrows | _ -> [])
               x.FunctionFits(FunctionType([], x.JoinArrows arrows), g)
           | _ -> false

    member private x.FunctionFits(f: Ty, g: Ty) : bool =
        match g with
        | FunctionType(parameters, arrows) ->
            x.Study(parameters, arrows) |> ignore
            arrows |> List.forall (fun a ->
                // The names and the keys that can be left out are part of what 'g' promises [4.16].
                (a.Parameters.IsEmpty
                 || match f with
                    | FunctionType(_, own) ->
                        own |> List.forall (fun c -> not (x.Takes(c, a.Input)) || x.Offers(c, a))
                    | _ -> false)
                && match x.Apply(f, a.Input) with
                   | Some(output, need) -> x.Fits(output, a.Output) && x.NeedFits(need, a.Needs)
                   | None -> false)
        | _ -> false

    /// Determines whether code that requires n can run where m is available [4.6].
    member x.NeedFits(n: Need, m: Need) =
        Set.isSubset n.Variables m.Variables
        && n.Services |> List.forall (fun (d, t) ->
            m.Services |> List.exists (fun (e, u) -> e = d && x.Fits(u, t)) || x.NeverFails(d, t))

    /// Whether a service is a '#Fail' whose type is 'Never'. A failure that cannot happen needs nobody to answer it, so
    /// such a need is always met [4.6].
    member x.NeverFails(d: Def, t: Ty) : bool =
        d.Name = "#Fail"
        && match t with
           | App(_, [ failure ]) -> x.IsEmpty failure
           | Con(_, _, [ FunctionType(_, [ raise' ]) ]) -> x.IsEmpty raise'.Input
           | _ -> false

    /// Joins types, dropping empty members and members that fit another member [4.1].
    member x.UnionOf(types: Ty list) : Ty = x.Join([], types)

    /// Adds types to the members of a union that this method made.
    member x.Extend(union: Ty, added: Ty) : Ty =
        match union with
        | Union members -> x.Join(members, [ added ])
        | one -> x.Join([ one ], [ added ])

    member private x.Join(normal: Ty list, types: Ty list) : Ty =
        let result = List<Ty>()
        // A literal fits only itself, its base type, 'Data', and 'Any', so literals are compared by hashing.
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
            | _ when x.Emptiness.IsSurelyEmpty t || result.Exists(fun o -> not (Structure.areApart t o) && x.Emptiness.SurelyFits(t, o)) -> ()
            | _ ->
                result.RemoveAll(fun o -> not (Structure.areApart t o) && x.Emptiness.SurelyFits(o, t)) |> ignore
                // Two plain set types that differ at only one key become one type.
                // 'Int - 0' and '0' are 'Int'.
                let restored (part: Ty) (other: Ty) =
                    match part with
                    | Where(inside, outside) ->
                        match outside |> List.filter (fun o -> not (x.Emptiness.SurelyFits(o, other))) with
                        | left when left.Length = outside.Length -> None
                        | left -> Some(whereOf inside left)
                    | _ -> None
                let merged =
                    match t with
                    | Con(None, keys, parts)
                    | Open(keys, parts, _, _, _) ->
                        let further m = struct (furtherAt (KPos 0) m, furtherAt (KLab "") m, optionalOf m)
                        result
                        |> Seq.tryPick (fun o ->
                            match o with
                            | (Con(None, other, otherParts) | Open(other, otherParts, _, _, _)) when other = keys && further o = further t ->
                                match
                                    List.zip otherParts parts
                                    |> List.indexed
                                    |> List.filter (fun (_, (p, q)) -> p <> q)
                                with
                                | [ index, (p, q) ] ->
                                    let joined = parts |> List.mapi (fun i part -> if i = index then x.UnionOf [ p; q ] else part)
                                    let struct (positions, labels, optional) = further t
                                    Some(o, openSet keys joined positions labels optional)
                                | _ -> None
                            | _ -> None)
                    | _ -> None
                match merged, restored t (Union(List.ofSeq result)) with
                | Some(old, replacement), _ ->
                    result.Remove old |> ignore
                    todo.AddFirst replacement |> ignore
                | None, Some replacement -> todo.AddFirst replacement |> ignore
                | None, None ->
                    match result |> Seq.tryPick (fun o -> restored o t |> Option.map (fun whole -> o, whole)) with
                    | Some(old, replacement) ->
                        result.Remove old |> ignore
                        todo.AddFirst replacement |> ignore
                    | None -> ()
                    result.Add t
        // The literals take their places in the types that lack them.
        for i in 0 .. (if constants.Count = 0 then 0 else result.Count) - 1 do
            match result[i] with
            | Where(inside, outside) ->
                result[i] <- whereOf inside (outside |> List.filter (function Constant l -> not (present.Contains l) | _ -> true))
            | _ -> ()
        let absorbed (l: Lit) =
            result.Exists(fun o ->
                match o with
                | Top
                | Data -> true
                | Atom name -> name = baseOf l
                | Where _ -> x.Emptiness.SurelyFits(Constant l, o)
                | _ -> false)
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
        | Open(keys, parts, positions, labels, optional) ->
            x.OpenOf(keys, List.map widen parts, widen positions, widen labels, optional |> List.map (fun (label, t) -> label, widen t))
        | ArrayOf element -> ArrayOf(widen element)
        | App(d, arguments) -> App(d, List.map widen arguments)
        // What a value is not is as narrow as what one literal is.
        | Where(inside, _) -> inside |> List.map widen |> List.reduce (fun a b -> x.Both(a, b))
        | Top
        | Data
        | Atom _
        | Foreign _
        | TVar _
        | FunctionType _
        | Row _ -> t

    /// The values that are in both types [4.1].
    member x.Both(a: Ty, b: Ty) : Ty =
        if x.Emptiness.SurelyFits(a, b) then a
        elif x.Emptiness.SurelyFits(b, a) then b
        else x.UnionOf(x.Parts([ a; b ], []))

    /// The values of 'a' that are not in 'b' [4.1].
    member x.Without(a: Ty, b: Ty) : Ty =
        if b = never || x.Emptiness.AreSurelySeparate(a, b) then a else x.UnionOf(x.Parts([ a ], [ b ]))

    /// An intersection or a difference at a key of a set. Without an end, a recursive type would be written out here, so its
    /// name stays.
    member private x.At(inside: Ty list, outside: Ty list) : Ty =
        let t = Where(inside, outside)
        if inside @ outside |> List.exists x.IsRecursive then
            if x.Emptiness.IsSurelyEmpty t then never
            else
                match inside |> List.tryFind (fun one -> x.Emptiness.SurelyFits(one, t)) with
                | Some whole -> whole
                | None ->
                    // The same types in one order, so that a recursive type comes back to types that were seen.
                    let rec flat (inside: Ty list) (outside: Ty list) =
                        let nested = inside |> List.map (function Where(i, o) -> flat i o | t -> [ t ], [])
                        List.collect fst nested, List.collect snd nested @ outside
                    let inside, outside = flat inside outside
                    Where(List.distinct inside |> List.sort, List.distinct outside |> List.sort)
        else
            match inside, outside with
            | [ a; b ], _ -> x.Both(a, b)
            | _ -> x.Without(inside.Head, outside.Head)

    /// Whether a name in a type stands for a type that refers to itself.
    member private x.IsRecursive(t: Ty) : bool =
        match t with
        | App(d, _) ->
            match recursive.TryGetValue d with
            | true, answer -> answer
            | _ ->
                let seen = HashSet<Def>()
                let rec reaches (t: Ty) =
                    match t with
                    | App(e, arguments) -> e = d || List.exists reaches arguments || seen.Add e && Option.exists reaches e.Body
                    | Con(_, _, parts)
                    | Union parts -> List.exists reaches parts
                    | Open(_, parts, positions, labels, optional) -> List.exists reaches (positions :: labels :: List.map snd optional @ parts)
                    | Where(inside, outside) -> List.exists reaches (inside @ outside)
                    | ArrayOf element -> reaches element
                    | FunctionType(_, arrows) ->
                        arrows |> List.exists (fun a -> reaches a.Input || reaches a.Output || List.exists (snd >> reaches) a.Needs.Services)
                    | Row need -> List.exists (snd >> reaches) need.Services
                    | Top
                    | Data
                    | Atom _
                    | Constant _
                    | Foreign _
                    | TVar _ -> false
                let answer = Option.exists reaches d.Body
                recursive[d] <- answer
                answer
        | Union types -> List.exists x.IsRecursive types
        | Where(inside, outside) -> List.exists x.IsRecursive (inside @ outside)
        | _ -> false

    /// A type in this one whose values are not data, or not all of them, for a message [4.1].
    member x.NotData(t: Ty) : Ty option =
        let seen = HashSet<Ty>(Structure.comparer)
        let rec find (t: Ty) =
            if not (seen.Add t) || x.Fits(t, Data) then None
            else
                x.Members t
                |> List.tryPick (fun m ->
                    match m with
                    | ArrayOf element -> find element
                    | Con(_, _, parts) -> List.tryPick find parts
                    | Open(_, parts, positions, labels, optional) -> List.tryPick find (parts @ positions :: labels :: List.map snd optional)
                    | m -> if x.Fits(m, Data) then None else Some(kindOf m))
        find t

    /// The members of an intersection or a difference: sets, arrays, and so on, whose parts are intersections and differences.
    /// What cannot be written without 'Where' remains one, such as 'Int - 0', 'Any - Int', and 'A & Int'.
    member private x.Parts(inside: Ty list, outside: Ty list) : Ty list =
        let t = Where(inside, outside)
        match parts.TryGetValue t with
        | true, found -> found
        // A recursive type leads to itself.
        | _ when not (dividing.Add t) -> [ t ]
        | _ ->
            try
                let whole = [ { Beside = []; Kind = Top; Literals = Set.empty; Others = [] } ]
                let left = outside |> List.fold (fun cells t -> x.Remove(cells, t)) (inside |> List.fold (fun cells t -> x.Narrow(cells, t)) whole)
                let found = left |> List.map (fun c -> c.Type) |> List.filter (x.Emptiness.IsSurelyEmpty >> not)
                if not x.Emptiness.IsOpen then parts[t] <- found
                found
            finally
                dividing.Remove t |> ignore

    /// The values of the cells that are in a type.
    member private x.Narrow(cells: Cell list, t: Ty) : Cell list =
        [ for cell in cells do
              for m in x.Unfold t do
                  match m with
                  | Where(inside, outside) ->
                      let within = inside |> List.fold (fun cells t -> x.Narrow(cells, t)) [ cell ]
                      yield! outside |> List.fold (fun cells t -> x.Remove(cells, t)) within
                  | Top -> yield cell
                  | TVar _
                  | Foreign _ -> yield cell.With m
                  | FunctionType _ when cell.Kind.IsFunctionType ->
                      // Two types with other names for a parameter have no function type that says both.
                      match x.Common(cell.Kind, m) with
                      | Some joined when x.Emptiness.SurelyFits(joined, cell.Kind) && x.Emptiness.SurelyFits(joined, m) ->
                          yield { cell with Kind = joined }
                      | _ -> yield cell.With m
                  | m ->
                      match x.Common(cell.Kind, m) with
                      | Some kind ->
                          let within = [ { cell with Kind = kind; Literals = Set.empty; Others = [] } ]
                          yield! cell.Outside |> List.fold (fun cells t -> x.Remove(cells, t)) within
                      | None -> () ]

    /// The sets or the arrays of 'Data' that are like those of a member.
    member private _.DataLike(m: Ty) : Ty option =
        match m with
        | ArrayOf _ -> Some(ArrayOf Data)
        | Con(Some d, keys, _) -> Some(Con(Some d, keys, [ for _ in keys -> Data ]))
        | Con _
        | Open _ -> Some(Open([], [], Data, Data, []))
        | _ -> None

    /// The common values of two members that are neither type parameters nor .NET types, if there can be any.
    member private x.Common(a: Ty, b: Ty) : Ty option =
        let both (a: Ty) (b: Ty) = if a = never || b = never then never else x.At([ a; b ], [])
        match a, b with
        | Top, t
        | t, Top -> Some t
        | Data, t
        | t, Data ->
            match x.DataLike t with
            | _ when t.IsFunctionType -> None
            | Some kind when not (x.Emptiness.SurelyFits(t, Data)) -> x.Common(t, kind)
            | _ -> Some t
        | Constant l, (Constant _ | Atom _) -> if b = a || b = Atom(baseOf l) then Some a else None
        | Atom _, Constant _ -> x.Common(b, a)
        | Atom _, Atom _ -> if a = b then Some a else None
        | Con(d, k, ps), Con(e, l, qs) when d = e && k = l ->
            let parts = List.map2 both ps qs
            if List.contains never parts then None else Some(Con(d, k, parts))
        | (Con(None, k, _) | Open(k, _, _, _, _)), (Con(None, l, _) | Open(l, _, _, _, _)) ->
            let keys = keysOf (max (positionCount k) (positionCount l)) (List.sort (List.distinct (labelsOf k @ labelsOf l)))
            match partsAt keys a, partsAt keys b with
            | Some ps, Some qs ->
                let parts = List.map2 both ps qs
                let further key = both (furtherAt key a) (furtherAt key b)
                let optional = [ for label, _ in optionalOf a @ optionalOf b -> label, further (KLab label) ]
                if List.contains never parts then None else Some(x.OpenOf(keys, parts, further (KPos 0), further (KLab ""), optional))
            | _ -> None
        | ArrayOf p, ArrayOf q -> Some(ArrayOf(x.At([ p; q ], [])))
        | FunctionType(bound, f), FunctionType(other, g) -> Some(FunctionType(List.distinct (bound @ other), x.JoinArrows(f @ g)))
        | _ -> None

    /// The values of the cells that are not in a type.
    member private x.Remove(cells: Cell list, t: Ty) : Cell list =
        let all = x.Unfold t
        cells
        |> List.collect (fun cell ->
            match cell.Kind, all with
            | Con(d, keys, parts), _ :: _ :: _ ->
                // The sets with the same keys are removed together, because each could divide what the others leave.
                let rows, others = all |> List.partition (function Con(e, l, _) -> e = d && l = keys | _ -> false)
                let rows = rows |> List.choose (function Con(_, _, row) -> Some row | _ -> None)
                let cells = x.RemoveRows(parts, rows) |> List.map (fun parts -> { cell with Kind = Con(d, keys, parts) })
                x.RemoveEach(cells, others)
            | _ -> x.RemoveEach([ cell ], all))

    member private x.RemoveEach(cells: Cell list, members: Ty list) : Cell list =
        members |> List.fold (fun cells m -> cells |> List.collect (fun cell -> x.RemoveMember(cell, m))) cells

    /// The parts of the sets that remain without the sets that have the parts of a row.
    member private x.RemoveRows(parts: Ty list, rows: Ty list list) : Ty list list =
        match parts, rows with
        | _, [] -> [ parts ]
        | [], _ -> []
        | [ part ], _ ->
            match x.At([ part ], [ Union(List.map List.head rows) ]) with
            | Union [] -> []
            | rest -> [ [ rest ] ]
        | part :: further, _ when rows |> List.forall (fun row -> row.Head.IsConstant) ->
            // Rows with different literals have nothing in common, so each divides only the sets with its literal.
            let groups = rows |> List.groupBy List.head
            [ match x.At([ part ], [ Union(List.map fst groups) ]) with
              | Union [] -> ()
              | rest -> yield rest :: further
              for literal, rows in groups do
                  match x.At([ part; literal ], []) with
                  | Union [] -> ()
                  | own -> for rest in x.RemoveRows(further, List.map List.tail rows) do yield own :: rest ]
        | _ -> rows |> List.fold (fun left row -> left |> List.collect (fun parts -> x.RemoveRow(parts, row))) [ parts ]

    /// The same for one row. The first key at which a set is not in the row tells the results apart: results that overlap
    /// would multiply with each row that follows.
    member private x.RemoveRow(parts: Ty list, row: Ty list) : Ty list list =
        [ let mutable parts = parts
          for i, q in List.indexed row do
              if not (List.contains never parts) then
                  match x.At([ parts[i] ], [ q ]) with
                  | Union [] -> ()
                  | rest -> yield List.updateAt i rest parts
                  parts <- List.updateAt i (x.At([ parts[i]; q ], [])) parts ]

    /// Whether the sets of a member can have a label with a value that is not in this type.
    member private x.IsNarrower(sets: Ty, keys: Key list) (label: string, t: Ty) : bool =
        not (List.contains (KLab label) keys) && not (x.Emptiness.SurelyFits(furtherAt (KLab label) sets, t))

    member private x.RemoveMember(cell: Cell, m: Ty) : Cell list =
        let sets (parts: Ty list) (row: Ty list) (make: Ty list -> Ty) =
            x.RemoveRow(parts, row) |> List.map (fun parts -> { cell with Kind = make parts })
        match cell.Kind, m with
        | _, Top -> []
        | kind, Data when (x.DataLike kind).IsSome ->
            if x.Emptiness.SurelyFits(kind, Data) then []
            else
                let like = (x.DataLike kind).Value
                // What nothing but the difference says is written with 'Data'.
                [ for cell in x.RemoveMember(cell, like) ->
                      { cell with Others = cell.Others |> List.map (fun t -> if t = like then Data else t) } ]
        | _, Where(inside, outside) ->
            // A value is not in 'A & B - C' if it is not in 'A'; or in 'A', but not in 'B'; or in both and in 'C'.
            [ let mutable within = [ cell ]
              for t in inside do
                  yield! x.Remove(within, t)
                  within <- x.Narrow(within, t)
              for t in outside do
                  yield! x.Narrow(within, t)
                  within <- x.Remove(within, t) ]
        | Constant l, (Constant _ | Atom _) -> if m = cell.Kind || m = Atom(baseOf l) then [] else [ cell ]
        | Atom name, Constant l -> [ if baseOf l = name then { cell with Literals = cell.Literals.Add l } else cell ]
        | Atom _, Atom _ -> if m = cell.Kind then [] else [ cell ]
        | Con(d, k, ps), Con(e, l, qs) -> if d = e && k = l then sets ps qs (fun parts -> Con(d, k, parts)) else [ cell ]
        | Con(None, keys, ps), Open _ ->
            match partsAt keys m with
            | Some qs -> sets ps qs (fun parts -> Con(None, keys, parts))
            | None -> [ cell ]
        | (Top | Data), _ when cell.Beside.IsEmpty && Structure.isValue m && cell.Others |> List.forall (fun o -> Structure.isValue o && o <> m) ->
            [ { cell with Others = m :: cell.Others } ]
        // Of a label that 'm' takes with some values only, the sets with others stay.
        | Open(k, _, _, _, _), Open(own, others, f, g, optional) when optional |> List.exists (x.IsNarrower(cell.Kind, k)) ->
            let label, t = optional |> List.find (x.IsNarrower(cell.Kind, k))
            let values = furtherAt (KLab label) cell.Kind
            let every = openSet own others f g ((label, x.UnionOf [ values; t ]) :: optional)
            let without = Open([ KLab label ], [ x.At([ values ], [ t ]) ], Top, Top, [])
            x.RemoveMember(cell, Where([ every ], [ without ]))
        // Which sets have a label that others lack, only the difference says.
        | Open(k, _, e, l, optional), (Con(None, own, _) | Open(own, _, _, _, _)) when
            List.isEmpty (List.except (labelsOf k) (labelsOf own))
            && "" :: List.map fst (optional @ optionalOf m)
               |> List.forall (fun label ->
                   List.contains (KLab label) k || x.Emptiness.SurelyFits(furtherAt (KLab label) cell.Kind, furtherAt (KLab label) m))
            ->
            let least, first, f = positionCount own, positionCount k, furtherAt (KPos 0) m
            let count = max least first
            let keys count = keysOf count (labelsOf k)
            match partsAt (keys count) cell.Kind, partsAt (keys count) m with
            | Some parts, Some others ->
                let withParts positions (count, parts) = x.OpenOf(keys count, parts, positions, l, optional)
                let at positions count = { cell with Kind = withParts positions (count, (partsAt (keys count) cell.Kind).Value) }
                // The sets with fewer positions than those of 'm' stay, and so do those with more.
                [ for count in first .. least - 1 -> at never count ]
                @ sets parts others (fun parts -> withParts (if f = never then never else e) (count, parts))
                @ (if x.Emptiness.SurelyFits(e, f) then []
                   elif f = never then [ at e (count + 1) ]
                   else
                       match x.Common(withParts e (count, parts), Open(keys count, others, Top, Top, [])) with
                       // Some further position is not in 'f', which nothing but the difference says.
                       | Some kind -> [ { cell with Kind = kind; Others = m :: cell.Others } ]
                       | None -> [])
            | _ -> [ cell ]
        | _ when x.Emptiness.AreSurelySeparate(cell.Type, m) -> [ cell ]
        | _ when x.Emptiness.SurelyFits(cell.Type, m) -> []
        | _, Constant l -> [ { cell with Literals = cell.Literals.Add l } ]
        | _ ->
            let isIn (t: Ty) (other: Ty) = x.Emptiness.SurelyFits(other, t)
            [ { cell with
                  Literals = cell.Literals |> Set.filter (Constant >> isIn m >> not)
                  Others = m :: List.filter (isIn m >> not) cell.Others } ]

    /// Combines branches that have equal requirements and output [4.5].
    member x.JoinArrows(arrows: Signature list) : Signature list =
        let result = List<Signature>()
        for a in arrows do
            match result.FindIndex(fun z -> z.Needs = a.Needs && z.Output = a.Output && z.Parameters = a.Parameters) with
            | -1 -> result.Add a
            | i -> result[i] <- { result[i] with Input = x.UnionOf [ result[i].Input; a.Input ] }
        List.ofSeq result

    /// Removes the branches of an inferred function that add nothing: another branch accepts all that they accept, and
    /// gives at least what they give.
    member x.Simplify(arrows: Signature list) : Signature list =
        let subsumes (b: Signature) (a: Signature) =
            x.Fits(a.Input, b.Input) && x.Fits(a.Output, b.Output) && x.NeedFits(a.Needs, b.Needs) && x.Offers(b, a)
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
                    if x.Emptiness.IsSurelyEmpty joined then
                        raise (CompileError("4.6", $"The requirements for '{d.Name}' contradict each other.", pos))
                    services[d] <- joined
                | _ -> services[d] <- t
            needOf [ for pair in services -> pair.Key, pair.Value ] (Set.union a.Variables b.Variables)

    /// Applies a function type to an input. Returns None if the input is not accepted [4.5].
    member x.Apply(f: Ty, input: Ty) : (Ty * Need) option =
        if x.IsEmpty input then Some(never, noNeed)
        else
            match f with
            | FunctionType(parameters, arrows) ->
                let arrows =
                    if parameters.IsEmpty then arrows
                    else
                        let bounds = Bounds(x, parameters, x.Study(parameters, arrows))
                        let instances = arrows |> List.map bounds.Instantiate
                        for a in instances do
                            for m in x.Members input do
                                let taken = x.InputFor(a, m)
                                if x.Meets(m, taken) then bounds.Flow(m, taken)
                        let solution = bounds.All()
                        instances |> List.map (x.SubstArrow solution)
                let fits =
                    if arrows |> List.forall (fun a -> a.Parameters.IsEmpty) then
                        x.Fits(input, Union [ for a in arrows -> a.Input ])
                    else
                        // Each branch takes a set by its own names and defaults.
                        x.Members input
                        |> List.forall (fun m ->
                            x.IsEmpty m
                            || x.Fits(m, Union [ for a in arrows do yield! x.Accepted(a, m) ]))
                if not fits then None
                else
                    let chosen = arrows |> List.filter (fun a -> x.Takes(a, input))
                    let need = chosen |> List.fold (fun acc a -> x.Merge(acc, a.Needs, None)) noNeed
                    Some(x.UnionOf [ for a in chosen -> a.Output ], need)
            | _ -> invalidArg "f" "The type is not a function type."

    member x.Same(a, b) = x.Fits(a, b) && x.Fits(b, a)

    /// Studies the parameters of a generic function before they are solved or used in its body. Returns those that are
    /// state: functions in the inputs both receive values of them and return them [4.10]. Notes the services that a set of
    /// requirements cannot contain: a function that is received takes them from whoever calls it, beside the set [4.6].
    member x.Study(parameters: Var list, arrows: Signature list) : Set<Var> =
        if parameters.IsEmpty then Set.empty
        else
            let seen = HashSet<struct (Ty * int)>()
            let received = HashSet<Var>()
            let returned = HashSet<Var>()
            // Whether 't' is in what the generic function receives and not in what it returns.
            let mutable inputs = true
            // 'sign' is 0 outside functions, 1 for a value that a received function returns, and -1 for one that it receives.
            let rec walk (t: Ty) (sign: int) =
                match t with
                | TVar v when inputs ->
                    if sign < 0 then received.Add v |> ignore
                    elif sign > 0 then returned.Add v |> ignore
                | FunctionType(_, inner) ->
                    let sign = if sign = 0 then 1 else sign
                    for a in inner do
                        walk a.Input -sign
                        walk a.Output sign
                        for _, service in a.Needs.Services do walk service -sign
                        if sign > 0 then
                            for v in parameters do
                                if a.Needs.Variables.Contains v then
                                    for d, _ in a.Needs.Services do v.Lacks <- v.Lacks.Add d
                | ArrayOf e -> walk e sign
                | Union xs
                | Con(_, _, xs)
                | Where(xs, _) -> for y in xs do walk y sign
                | Open(_, xs, positions, labels, optional) -> for y in positions :: labels :: List.map snd optional @ xs do walk y sign
                | App _ -> if seen.Add(struct (t, sign)) then for m in x.Members t do walk m sign
                | TVar _
                | Top
                | Data
                | Atom _
                | Constant _
                | Foreign _
                | Row _ -> ()
            for a in arrows do walk a.Input 0
            inputs <- false
            for a in arrows do
                walk a.Output -1
                for _, service in a.Needs.Services do walk service 0
            parameters |> List.filter (fun v -> received.Contains v && returned.Contains v) |> Set.ofList

    /// Fails if needs that are given for a parameter have a service that it cannot contain, or may have it [4.6].
    member _.Accepts(v: Var, need: Need) =
        for d in v.Lacks do
            if need.Services |> List.exists (fun (e, _) -> e = d) || need.Variables |> Set.exists (fun w -> not (w.Lacks.Contains d)) then
                failHere "4.6" $"'..{v.Name}' cannot contain '{d.Name}'."

    // ---- display ----

    member x.Show(t: Ty) : string = x.ShowIn(t, true)

    /// The type 'Name[arguments]' that is this one, if there are such arguments.
    member x.Named(d: Def, t: Ty) : Ty option =
        let bounds = Bounds(x, d.Params, Set.empty)
        let own = applied d
        let body = match x.Members own with [ one ] -> one | members -> Union members
        bounds.Flow(t, bounds.InstantiateType body)
        try
            let named = x.Subst (bounds.All()) (bounds.InstantiateType own)
            if x.Same(named, t) then Some named else None
        with CompileError _ -> None

    /// The syntax of a type of data, or none if no source can write it.
    member x.Written(t: Ty, pos: Pos) : TypeX option =
        let rec go (t: Ty) : TypeX =
            let others (positions: Ty) (labels: Ty) =
                { Any = false
                  Positions = (if positions = never then None else Some(go positions))
                  Labels = (if labels = never then None else Some(go labels)) }
            let node =
                match t with
                | Top -> TName("Any", [])
                | Data -> TName("Data", [])
                | Atom name -> TName(name, [])
                | Foreign name -> TForeign name
                | Constant l -> TLiteral l
                | ArrayOf element -> TName("Array", [ go element ])
                | App(d, arguments) -> TName(d.Name, List.map go arguments)
                | Union [] -> TName("Never", [])
                | Union members -> TOr(List.map go members)
                | Where(inside, outside) ->
                    let both = List.map go inside |> List.reduce (fun a b -> TypeX(pos, TBoth(a, b)))
                    let (TypeX(_, node)) = outside |> List.fold (fun a b -> TypeX(pos, TWithout(a, go b))) both
                    node
                | Con(None, keys, parts) -> TSet(List.zip keys (List.map go parts), Others.none)
                | Open(keys, parts, positions, labels, []) -> TSet(List.zip keys (List.map go parts), others positions labels)
                | Con(Some d, _, _) ->
                    match x.Named(d, t) with
                    | Some(App _ as named) ->
                        let (TypeX(_, node)) = go named
                        node
                    | _ -> raise (System.NotSupportedException())
                | Open _
                | FunctionType _
                | TVar _
                | Row _ -> raise (System.NotSupportedException())
            TypeX(pos, node)
        try Some(go t)
        with :? System.NotSupportedException -> None

    member private x.ShowIn(t: Ty, top: bool) : string =
        let element key (text: string) =
            match key with
            | KLab l -> $"{l} = {text}"
            | KPos _ -> text
        match t with
        | Top -> "Any"
        | Data -> "Data"
        | Atom name
        | Foreign name -> name
        // As i source writes it.
        | Constant(LInt n) -> I.Runtime.Runtime.Show(nonNull (box n))
        | Constant(LFloat f) -> I.Runtime.Runtime.Show(nonNull (box f))
        | Constant(LStr text) -> I.Runtime.Runtime.Show(nonNull (box text))
        | TVar v -> v.Name
        | Row need -> x.ShowNeed need
        | ArrayOf e -> $"Array[{x.Show e}]"
        | App(d, []) -> d.Name
        | App(d, arguments) -> let list = arguments |> List.map x.Show |> String.concat ", " in $"{d.Name}[{list}]"
        | Union [] -> "Never"
        | Union xs ->
            // What takes the place of a type parameter can be a member that is there already.
            let shown = xs |> List.distinct |> List.map (fun y -> x.ShowIn(y, false))
            // A type with very many members, such as that of a table, is shortened.
            if shown.Length <= 12 then String.concat " | " shown
            else String.concat " | " (List.take 8 shown @ [ "..."; List.last shown ])
        | Where(inside, outside) ->
            match (if x.IsRecursive t then [ t ] else x.Parts(inside, outside)) with
            | [ Where(inside, outside) ] ->
                let operand (t: Ty) =
                    match t with
                    | Union(_ :: _ :: _)
                    | Where _ -> "{ " + x.ShowIn(t, false) + " }"
                    | t -> x.ShowIn(t, false)
                let shown = List.map operand outside
                let shown = if shown.Length <= 12 then shown else List.take 8 shown @ [ "..."; List.last shown ]
                String.concat " - " (String.concat " & " (List.map operand inside) :: shown)
            | members -> x.ShowIn(Union members, top)
        | Open(keys, parts, positions, labels, optional) when optional |> List.exists (fun (_, t) -> t = never) ->
            // Only the difference says that a set lacks a label.
            let lacking, optional = optional |> List.partition (fun (_, t) -> t = never)
            let sets = Open(keys, parts, positions, labels, optional)
            x.ShowIn(Where([ sets ], [ for label, _ in lacking -> Open([ KLab label ], [ Top ], Top, Top, []) ]), top)
        | Open(keys, parts, _, _, _) ->
            let body = x.WithOthers(t, List.map2 (fun k p -> k, element k (x.Show p)) keys parts) |> List.map snd |> String.concat ", "
            $"({body})"
        | Con(d, keys, parts) ->
            let body = List.map2 (fun k p -> element k (x.Show p)) keys parts |> String.concat ", "
            match d with
            | None -> $"({body})"
            | Some d ->
                match x.Named(d, t) with
                | Some named -> x.Show named
                | None -> d.Name + "{" + body + "}"
        | FunctionType(parameters, arrows) ->
            let arrow a =
                let needs = if a.Needs = noNeed then "" else " <- " + x.ShowNeed a.Needs
                // After '->', '&' starts the next branch.
                let isGrouped = x.Kinds a.Output <> x.Members a.Output && (x.ShowIn(a.Output, false)).Contains " & "
                let output = x.ShowIn(a.Output, false)
                x.ShowInput a + needs + " -> " + (if isGrouped then "{ " + output + " }" else output)
            let text = arrows |> List.map arrow |> String.concat " & "
            let text =
                if parameters.IsEmpty then text
                else
                    let names = parameters |> List.map (fun v -> v.Name) |> String.concat ", "
                    $"[{names}]{text}"
            if top then text else "{ " + text + " }"

    /// The items of a plain set type, each with its key, together with those that say which other keys there can be.
    member private x.WithOthers(t: Ty, items: (Key * string) list) : (Key * string) list =
        let positions, labels = items |> List.partition (fst >> _.IsKPos)
        // As in the input of a function, '= _' says that a set can lack the label.
        let labels = labels @ [ for label, t in optionalOf t -> KLab label, $"{label} = {x.Show t} = _" ]
        match furtherAt (KPos 0) t, furtherAt (KLab "") t with
        | Top, Top -> positions @ labels @ [ KPos positions.Length, ".." ]
        | further, others ->
            let item key start t = if t = never then [] else [ key, start + x.ShowIn(t, false) ]
            positions @ item (KPos positions.Length) ".." further @ labels @ item (KLab "") ".. = " others

    /// The parameters of a branch as a function type writes them, each with its key. One that can be left out has `= _`.
    member x.ShowParameters(a: Signature) : (Key * string) list =
        let shown (keys: Key list) (parts: Ty list) =
            List.map2 (fun key part ->
                let parameter = a.Parameters |> List.tryFind (fun p -> p.Key = key)
                let text =
                    match key, parameter with
                    | KLab label, _ -> $"{label} = {x.Show part}"
                    | KPos _, Some { Name = Some name } -> $"{name} : {x.Show part}"
                    | KPos _, _ -> x.Show part
                match parameter with
                | Some { Optional = true } -> key, text + " = _"
                | _ -> key, text) keys parts
        match a.Input with
        | Con(None, keys, parts) -> shown keys parts
        | Open(keys, parts, _, _, _) -> x.WithOthers(a.Input, shown keys parts)
        | input -> [ KPos 0, x.Show input ]

    /// The input of a branch, with the names of its parameters.
    member private x.ShowInput(a: Signature) : string =
        match a.Input with
        | Con(None, _, _)
        | Open _ when not a.Parameters.IsEmpty ->
            let body = x.ShowParameters a |> List.map snd |> String.concat ", "
            $"({body})"
        | Union members when not a.Parameters.IsEmpty ->
            members |> List.map (fun m -> x.ShowInput { a with Input = m }) |> String.concat " | "
        | input -> x.Show input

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
    // The parameters that count as known, although nothing may have reached them.
    let mutable settled = Set.empty<Var>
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
        // A value for 'A & T' or 'A - T' is one for 'A'. Whether it is in the rest is seen when 'A' is known.
        match t with
        | TVar v when v.Flexible -> Some v
        | Where(inside, _) -> inside |> List.tryPick (function TVar v when v.Flexible -> Some v | _ -> None)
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
            algebra.Accepts(v, n)
        | TypeArgument _ -> ()
        result

    member _.IsEmpty = instances.IsEmpty
    member _.Count = instances.Length
    member _.HasStates = not states.IsEmpty
    /// Gives states the base types of the literals that start them.
    member _.WidenStates() = widenStates <- true
    /// Gives up all literal types, for inference that does not converge with them.
    member _.WidenAll() = widenAll <- true
    /// Counts the type parameters in a type as known: those that received nothing are 'Never'.
    member _.Settle(t: Ty) =
        for v in typeVars t do
            if v.Flexible && v.Kind <> Some NeedKind then settled <- settled.Add v
    member _.InstantiateType t = algebra.Subst substitution t
    member _.Instantiate(a: Signature) = algebra.SubstArrow substitution a

    /// Returns the arguments of the parameters that have a bound, and of those that are settled.
    member _.Known() : Map<Var, Argument> =
        instances
        |> List.choose (fun (_, f) ->
            if lower.ContainsKey f || upper.ContainsKey f || settled.Contains f then Some(f, value f) else None)
        |> Map.ofList

    member _.All() : Map<Var, Argument> = instances |> List.map (fun (_, f) -> f, value f) |> Map.ofList

    /// Makes a usable as b.
    member x.Flow(a: Ty, b: Ty) =
        if algebra.IsEmpty a then
            // What has no values, such as an expression with an error, has no element of any type either.
            for v in typeVars b do
                if v.Flexible && v.Kind <> Some NeedKind then addLower v (TypeArgument never)
        else x.FlowIn(a, b, Set.empty)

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
                                    match kindOf m, kindOf t with
                                    | ArrayOf _, ArrayOf _
                                    | FunctionType _, FunctionType _ -> true
                                    | Atom p, Atom q
                                    | Foreign p, Foreign q -> p = q
                                    | Constant p, Atom q -> baseOf p = q
                                    | Constant p, Constant q -> p = q
                                    | Con(d, k, _), Con(e, l, _) -> d = e && k = l
                                    | Con(None, keys, _), Open _ -> (partsAt keys t).IsSome
                                    // A label that only one of them asks for can be one of the others.
                                    | (Open(k, _, _, _, _) as given), (Open(own, _, _, _, _) as taken) ->
                                        let has (m: Ty) (keys: Key list) = keys |> List.forall (fun key -> key.IsKPos || typeAt key m <> never)
                                        has taken k && has given own
                                    | _ -> false)
                            for t in similar do
                                match kindOf m, kindOf t with
                                | Con(_, _, ps), Con(_, _, qs) -> List.iter2 (fun p q -> x.FlowIn(p, q, seen)) ps qs
                                | Con(_, keys, ps), Open _ ->
                                    List.iter2 (fun p q -> x.FlowIn(p, q, seen)) ps (partsAt keys t).Value
                                | (Open(k, _, _, _, _) as given), (Open(l, _, _, _, _) as taken) ->
                                    let optional = [ for label, _ in optionalOf given @ optionalOf taken -> KLab label ]
                                    for key in List.distinct (k @ l @ optional) @ [ KPos System.Int32.MaxValue; KLab "" ] do
                                        match typeAt key given, typeAt key taken with
                                        | p, q when p <> never && q <> never -> x.FlowIn(p, q, seen)
                                        | _ -> ()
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
                let flow (c: Signature) =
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
                if not parameters.IsEmpty then
                    let input = algebra.Subst (x.Known()) target.Input
                    match algebra.Apply(f, input) with
                    | Some(output, need) when not (hasFlexible input) ->
                        flow { Input = input; Needs = need; Output = output; Parameters = [] }
                    | _ -> ()
                else
                    x.FlowBranches(arrows, target.Input, flow)
        | _ -> ()

    /// Passes on what the branches say that take what is known to come in, so that 'math.max' on integers yields only
    /// integers. What one yields can be what another one takes, so they are asked again until no more of them do. If none
    /// takes it, all of them are asked, and the check that follows says what is wrong.
    member private x.FlowBranches(arrows: Signature list, input: Ty, flow: Signature -> unit) =
        let fitting (given: Ty) (branches: Signature list) = branches |> List.partition (fun a -> algebra.Takes(a, given))
        let possible, _ = fitting input arrows
        // A parameter of which nothing is known yet can be anything.
        let known () =
            let unknown =
                [ for v in typeVars input do
                      if v.Flexible && v.Kind <> Some NeedKind then v, TypeArgument Top ]
            algebra.Subst (Map.fold (fun m v bound -> Map.add v bound m) (Map.ofList unknown) (x.Known())) input
        let rec ask (rest: Signature list) (isFirst: bool) =
            match fitting (known ()) rest with
            | [], _ when isFirst -> for a in rest do flow { a with Input = algebra.InputFor(a, input) }
            | [], _ -> ()
            | found, others ->
                for a in found do flow { a with Input = algebra.InputFor(a, input) }
                ask others false
        ask possible true
