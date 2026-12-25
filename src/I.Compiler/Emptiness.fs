// SPDX-License-Identifier: GPL-3.0-or-later

/// Sections 4.3 and 4.4 of SPEC.md: the one question to which the rules about types lead, whether a set has a value.
namespace I.Compiler

open System
open System.Collections.Generic

/// Sorted arrays of numbers without duplicates.
module private Numbers =
    let contains (n: int) (all: int[]) = Array.BinarySearch(all, n) >= 0

    let add (n: int) (all: int[]) =
        match Array.BinarySearch(all, n) with
        | i when i >= 0 -> all
        | i -> Array.insertAt ~~~i n all

    let union (a: int[]) (b: int[]) =
        if b.Length = 1 then add b[0] a
        elif a.Length = 0 then b
        elif b |> Array.forall (fun n -> contains n a) then a
        else Array.append a b |> Array.distinct |> Array.sort

    let concat (all: int[] list) = Array.concat all |> Array.distinct |> Array.sort

    let comparer =
        { new IEqualityComparer<int[]> with
            member _.Equals(a, b) = ReadOnlySpan(a).SequenceEqual(ReadOnlySpan b)
            member _.GetHashCode all =
                let mutable hash = HashCode()
                for n in all do hash.Add n
                hash.ToHashCode() }

    let pairs =
        { new IEqualityComparer<struct (int[] * int[])> with
            member _.Equals(struct (a, b), struct (c, d)) = comparer.Equals(a, c) && comparer.Equals(b, d)
            member _.GetHashCode(struct (a, b)) = HashCode.Combine(comparer.GetHashCode a, comparer.GetHashCode b) }

/// Types compared by what is written, not by their values.
module internal Structure =
    // The hash code of an F# list depends only on its first elements, which are the same in the many types that come of
    // matching the members of a wide set.
    let rec private code (t: Ty) =
        match t with
        | Con(d, _, parts) -> combined (hash d) parts
        | Variadic(_, parts, element) -> combined (code element) parts
        | App(d, arguments) -> combined (hash d) arguments
        | Union members -> combined 1 members
        | Where(inside, outside) -> combined (combined 3 inside) outside
        | ArrayOf element -> HashCode.Combine(2, code element)
        | t -> hash t

    and private combined first (parts: Ty list) = parts |> List.fold (fun state part -> HashCode.Combine(state, code part)) first

    /// Whether it is plain to see that two members have no common value: they have different literals somewhere, or keys.
    let rec areApart (a: Ty) (b: Ty) =
        match a, b with
        | Constant l, Constant k -> l <> k
        | Constant l, Atom name
        | Atom name, Constant l -> baseOf l <> name
        | Atom m, Atom n -> m <> n
        | Con(d, k, ps), Con(e, l, qs) -> d <> e || k <> l || List.exists2 areApart ps qs
        | _ -> false

    /// Whether a type is written with literals only, so that it holds one value.
    let rec isValue (t: Ty) =
        match t with
        | Constant _ -> true
        | Con(_, _, parts) -> List.forall isValue parts
        | _ -> false

    let comparer =
        { new IEqualityComparer<Ty> with
            member _.Equals(a, b) = LanguagePrimitives.PhysicalEquality a b || a = b
            member _.GetHashCode t = code t }

/// Decides whether a value is in all of some types and in none of others. 'unfold' lists the members of the union that a type
/// is, with names replaced by what they stand for, 'holds' says whether a .NET type can hold the values of a type, and 'fits'
/// whether every function that is in all of some function types is in another one.
type internal Emptiness(unfold: Ty -> Ty list, holds: string -> Ty -> bool, fits: Ty list -> Ty -> bool) =
    /// Each type has a number, so that a question about types is short, and equal questions are found fast.
    let types = List<Ty>()
    let numbers = Dictionary<Ty, int>(Structure.comparer)
    /// The numbers of the members of a type, and of the types at the keys of a member, once they are asked for.
    let membersOf = List<int[] | null>()
    let partsOf = List<int[] | null>()
    /// Unions with the same members have one number.
    let unions = Dictionary<int[], int>(Numbers.comparer)

    let add (t: Ty) =
        match numbers.TryGetValue t with
        | true, n -> n
        | _ ->
            types.Add t
            membersOf.Add null
            partsOf.Add null
            numbers[t] <- types.Count - 1
            types.Count - 1

    /// The type of all values.
    let top = add Top

    let atoms (n: int) : int[] =
        match membersOf[n] with
        | null ->
            let all =
                match types[n] with
                | App _
                | Union _ as t -> unfold t |> List.map add |> Array.ofList |> Array.distinct |> Array.sort
                | _ -> [| n |]
            membersOf[n] <- all
            all
        | all -> all

    let numberOf (t: Ty) =
        let n = add t
        match atoms n with
        | [| one |] -> one
        | all ->
            match unions.TryGetValue all with
            | true, first -> first
            | _ ->
                unions[all] <- n
                n

    let parts (n: int) : int[] =
        match partsOf[n] with
        | null ->
            let all =
                match types[n] with
                | ArrayOf element -> [| numberOf element |]
                | Con(_, _, parts) -> parts |> List.map numberOf |> Array.ofList
                | _ -> [||]
            partsOf[n] <- all
            all
        | all -> all

    /// The types at these keys, if the member has sets with exactly them.
    let rowAt (d: Def option) (keys: Key list) (n: int) : int[] option =
        match types[n] with
        | Con(e, own, _) when e = d && own = keys -> Some(parts n)
        | Variadic _ as t when d.IsNone -> partsAt keys t |> Option.map (List.map numberOf >> Array.ofList)
        | _ -> None

    /// Whether two members certainly have no common value, as far as their kinds and keys show.
    let apart (a: Ty) (b: Ty) =
        match a, b with
        | (Top | TVar _), _
        | _, (Top | TVar _) -> false
        | FunctionType _, FunctionType _
        | ArrayOf _, ArrayOf _
        // .NET types can be related by inheritance.
        | Foreign _, Foreign _ -> false
        // Every i value is a .NET object, which a .NET type can hold.
        | Foreign n, Constant l
        | Constant l, Foreign n -> not (holds n (Atom(baseOf l)))
        | Foreign n, other
        | other, Foreign n -> not (holds n other)
        | Atom m, Atom n -> m <> n
        | Constant l, Constant k -> l <> k
        | Constant l, Atom n
        | Atom n, Constant l -> baseOf l <> n
        | Con(d, k, _), Con(e, l, _) -> d <> e || k <> l
        | Variadic(k, _, _), Variadic(l, _, _) -> labelsOf k <> labelsOf l
        | (Variadic _ as v), Con(None, keys, _)
        | Con(None, keys, _), (Variadic _ as v) -> (partsAt keys v).IsNone
        | _ -> true

    let known = Dictionary<struct (int[] * int[]), bool>(Numbers.pairs)
    /// The questions that are being answered, each with its depth.
    let trail = Dictionary<struct (int[] * int[]), int>(Numbers.pairs)
    /// The questions for which no value was found on the assumption that there is none for a question of the trail, each with
    /// the least depth of such a question, in the order in which they were asked.
    let tentative = Dictionary<struct (int[] * int[]), int>(Numbers.pairs)
    let waiting = List<struct (int[] * int[])>()
    /// The least depth of the assumptions on which the answer to the current question rests so far.
    let mutable assumed = Int32.MaxValue

    /// Whether a value is in every type of 'inside', and in no member of 'outside'.
    let rec hasValue (inside: int[]) (outside: int[]) : bool =
        if Numbers.contains top outside || inside |> Array.exists (fun n -> Numbers.contains n outside) then false
        else
            let key = struct (inside, outside)
            match known.TryGetValue key with
            | true, answer -> answer
            | _ ->
                match trail.TryGetValue key, tentative.TryGetValue key with
                // The values of recursive types are finite. So if there is a value, there is one that is found without asking
                // the same question on the way.
                | (true, depth), _
                | _, (true, depth) ->
                    assumed <- min assumed depth
                    false
                | _ -> study key

    /// Answers a question for the first time. An assumption can only hide a value. So a value is final, and its absence is as
    /// soon as it rests on no question further up the trail.
    and study (struct (inside, outside) as key) : bool =
        let depth = trail.Count
        let first = waiting.Count
        let outer = assumed
        assumed <- Int32.MaxValue
        trail[key] <- depth
        let mutable answer = None
        try
            answer <- Some(choose [] (List.ofArray inside) outside)
        finally
            let least = assumed
            assumed <- outer
            trail.Remove key |> ignore
            if answer = Some false && least < depth then
                for i in first .. waiting.Count - 1 do tentative[waiting[i]] <- min least tentative[waiting[i]]
                tentative[key] <- least
                waiting.Add key
                assumed <- min outer least
            else
                // What was assumed about this question is settled, and with it the answers that rest on it.
                for i in first .. waiting.Count - 1 do
                    tentative.Remove waiting[i] |> ignore
                    if answer = Some false then known[waiting[i]] <- false
                waiting.RemoveRange(first, waiting.Count - first)
                answer |> Option.iter (fun found -> known[key] <- found)
        answer.Value

    /// Whether there is no such value, and that rests on no assumption. Where more than the absence of a value follows from
    /// the answer, this is the question to ask.
    and hasNone (inside: int[]) (outside: int[]) : bool =
        let outer = assumed
        assumed <- Int32.MaxValue
        try not (hasValue inside outside) && assumed = Int32.MaxValue finally assumed <- outer

    /// Takes one member of each of the types 'open'' that a value has to be in, beside the members that are taken.
    and choose (chosen: int list) (open': int list) (outside: int[]) : bool =
        match open' with
        | [] -> isOutside chosen outside
        | t :: rest ->
            atoms t
            |> Array.exists (fun n ->
                match types[n] with
                | Where(inside, others) ->
                    let others = others |> List.map (numberOf >> atoms)
                    choose chosen (List.map numberOf inside @ rest) (Numbers.concat (outside :: others))
                | _ ->
                    chosen |> List.forall (fun other -> not (apart types[other] types[n]))
                    && choose (n :: chosen) rest outside)

    /// Replaces the intersections and differences of 'outside'. A value is not in 'A & B - C' if it is not in 'A', not in 'B',
    /// or in 'C'.
    and isOutside (chosen: int list) (outside: int[]) : bool =
        match outside |> Array.tryPick (fun n -> match types[n] with Where(i, o) -> Some(n, i, o) | _ -> None) with
        | None -> isLeft chosen outside
        | Some(n, inside, others) ->
            let outside = outside |> Array.filter ((<>) n)
            inside |> List.exists (fun t -> isOutside chosen (Numbers.union outside (atoms (numberOf t))))
            || others |> List.exists (fun t -> choose chosen [ numberOf t ] outside)

    /// Whether a value that is in each of these members is in no member of 'outside'.
    and isLeft (chosen: int list) (outside: int[]) : bool =
        if Numbers.contains top outside || chosen |> List.exists (fun n -> Numbers.contains n outside) then false
        else
            // Of the values of a type parameter and of a .NET type nothing is known, and other types never hold all of 'Any'.
            let concrete = chosen |> List.filter (fun n -> match types[n] with Top | TVar _ | Foreign _ -> false | _ -> true)
            match concrete with
            | [] -> true
            | first :: _ ->
                match types[first] with
                | Atom _
                | Constant _ ->
                    concrete
                    |> List.forall (fun n ->
                        match types[n] with
                        | Constant l -> not (Numbers.contains (add (Atom(baseOf l))) outside)
                        | _ -> true)
                | ArrayOf _ ->
                    // One element for each of the other types is enough. An empty array is in all of them.
                    let element = concrete |> List.map (fun n -> (parts n)[0]) |> Array.ofList |> Array.distinct |> Array.sort
                    outside
                    |> Array.forall (fun n ->
                        match types[n] with
                        | ArrayOf _ -> hasValue element (atoms (parts n).[0])
                        | _ -> true)
                | FunctionType _ ->
                    let functions = concrete |> List.map (fun n -> types[n])
                    outside
                    |> Array.forall (fun n ->
                        match types[n] with
                        | FunctionType _ as g -> not (fits functions g)
                        | _ -> true)
                | _ -> isLeftOfSets concrete outside

    and isLeftOfSets (chosen: int list) (outside: int[]) : bool =
        /// Whether a set with exactly these keys is left.
        let hasSet (d: Def option) (keys: Key list) (others: int[]) =
            match chosen |> List.map (rowAt d keys) with
            | rows when List.exists Option.isNone rows -> false
            | rows ->
                let rows = List.map Option.get rows
                let fields =
                    Array.init keys.Length (fun i ->
                        struct (rows |> List.map (fun row -> row[i]) |> Array.ofList |> Array.distinct |> Array.sort, [||]))
                fields |> Array.forall (fun (struct (inside, outside)) -> hasValue inside outside)
                && escapes fields (others |> Array.choose (rowAt d keys)) 0
        match chosen |> List.tryPick (fun n -> match types[n] with Con(d, keys, _) -> Some(d, keys) | _ -> None) with
        | Some(d, keys) -> hasSet d keys outside
        | None ->
            // Every number of positions up to the largest that a type writes is a question of its own.
            let written n = match types[n] with Con(_, keys, _) | Variadic(keys, _, _) -> positionCount keys | _ -> 0
            let first = types[List.head chosen]
            let others = outside |> Array.filter (fun n -> not (apart first types[n]))
            let least = chosen |> List.map written |> List.max
            let most = others |> Array.fold (fun count n -> max count (written n)) least
            let element n = match types[n] with Variadic(_, _, element) -> Some(numberOf element) | _ -> None
            let keysWith count =
                match first with
                | Variadic(keys, parts, element) -> fst (expand keys parts element count)
                | _ -> []
            // Of the sets with more positions, only a type with further positions has some, and it has none of those with a
            // further value that it does not allow.
            let further = chosen |> List.choose element |> Array.ofList |> Array.distinct |> Array.sort
            let tails = others |> Array.filter (fun n -> match element n with Some e -> not (hasValue further (atoms e)) | None -> false)
            seq { least .. most } |> Seq.exists (fun count -> hasSet None (keysWith count) others)
            || hasValue further [||] && hasSet None (keysWith most) tails

    /// Whether a set with a value at each of these keys is in none of the rows from 'next' on. Each key has a value.
    and escapes (fields: struct (int[] * int[])[]) (rows: int[][]) (next: int) : bool =
        if next = rows.Length then true
        else
            let row = rows[next]
            let within (inside: int[]) n = if n = top then inside elif inside = [| top |] then [| n |] else Numbers.add n inside
            if Seq.exists2 (fun (struct (inside, outside)) n -> hasNone (within inside n) outside) fields row then
                escapes fields rows (next + 1)
            else
                // A set is not in the row if its value at some key is not. The cases have no set in common: at the first such
                // key the value is outside, and at the keys before it inside. Cases that overlap would multiply with each row.
                let fields = Array.copy fields
                let rec from i =
                    i < fields.Length
                    && (let struct (inside, outside) = fields[i]
                        let without = Numbers.union outside (atoms row[i])
                        let isOutside =
                            hasValue inside without
                            && (fields[i] <- struct (inside, without)
                                escapes fields rows (next + 1))
                        isOutside
                        || (let inside = within inside row[i]
                            fields[i] <- struct (inside, outside)
                            hasValue inside outside && from (i + 1)))
                from 0

    /// Whether a value is in both types.
    member _.Meets(a: Ty, b: Ty) : bool = hasValue (Numbers.add (numberOf a) [| numberOf b |]) [||]

    /// Whether every value of 'a' is a value of 'b'.
    member _.Fits(a: Ty, b: Ty) : bool =
        let a, b = numberOf a, numberOf b
        a = b || not (hasValue [| a |] (atoms b))

    member _.IsEmpty(t: Ty) : bool = not (hasValue [| numberOf t |] [||])

    /// Whether a question is being answered, on whose assumptions other answers can rest.
    member _.IsOpen : bool = trail.Count > 0

    /// The same as 'Fits', 'IsEmpty', and not 'Meets', unless a question about recursive types is open and its answer
    /// matters. Then they say no, so that a type that is made meanwhile keeps all its values.
    member _.SurelyFits(a: Ty, b: Ty) : bool =
        let a, b = numberOf a, numberOf b
        a = b || hasNone [| a |] (atoms b)

    member _.AreSurelySeparate(a: Ty, b: Ty) : bool = hasNone (Numbers.add (numberOf a) [| numberOf b |]) [||]

    member _.IsSurelyEmpty(t: Ty) : bool =
        match t with
        | Top
        | Atom _
        | Constant _
        | Foreign _
        | TVar _
        | ArrayOf _
        | FunctionType _
        | Con(_, [], []) -> false
        | _ -> hasNone [| numberOf t |] [||]
