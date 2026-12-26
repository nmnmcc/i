// SPDX-License-Identifier: GPL-3.0-or-later

/// Section 4 of SPEC.md: the answers about types, compared with their meaning. The types of these tests have so few
/// values that a list of them says exactly what the answers have to be.
module I.Tests.TypeTests

open System
open Xunit
open I.Compiler

type private Value =
    /// '2' stands for every number of which no type says more than that it is an 'Int'.
    | Number of int
    | Word of string
    /// A function, which is the only kind of value here that is not data.
    | Action
    | Made of constructor: string * (Key * Value) list

/// A constructor with a type parameter for each of its keys, such as '#Two = [A0, A1](A0, A1)'.
let private constructor (name: string) (keys: Key list) =
    let parameters = keys |> List.mapi (fun i _ -> Var.Create $"A{i}")
    let d = { Def.Create(name, parameters) with IsNominal = true }
    d.Body <- Some(Con(Some d, keys, List.map TVar parameters))
    d

let private leaf, box, two = constructor "#Leaf" [], constructor "#Box" [ KLab "value" ], constructor "#Two" [ KPos 0; KPos 1 ]

/// The most positions of the sets that 'meaning' lists. The types write one at most, so if there is a value that two of them
/// tell apart, there is one that is not longer.
[<Literal>]
let private Longest = 3

/// The labels of the sets that 'meaning' lists: 'a' and 'b', which the types write, and two that they do not.
let private labels = [ "a"; "b"; "c"; "d" ]

/// A type of functions. Of two such types the tests of Section 4.5 ask, so here is one.
let private action = FunctionType([], [ { Input = unitType; Needs = noNeed; Output = unitType; Parameters = [] } ])

let rec private isData (value: Value) =
    match value with
    | Action -> false
    | Made(_, parts) -> parts |> List.forall (snd >> isData)
    | _ -> true

let rec private meaning (t: Ty) : Set<Value> =
    let sets (d: Def option) keys parts =
        List.zip keys parts
        |> List.fold (fun found (key, part) ->
            [ for others in found do for value in meaning part -> others @ [ key, value ] ]) [ [] ]
        |> List.map (fun items -> Made((match d with Some d -> d.Name | None -> ""), items))
    match t with
    // The values of 'Data' have no end, so it is listed only beside a type that has one.
    | Where(inside, outside) ->
        let withData, inside = inside |> List.partition _.IsData
        let fromData, outside = outside |> List.partition _.IsData
        let left = Set.difference (Set.intersectMany (List.map meaning inside)) (Set.unionMany (List.map meaning outside))
        left |> Set.filter (fun v -> (withData.IsEmpty || isData v) && (fromData.IsEmpty || not (isData v)))
    | FunctionType _ -> set [ Action ]
    | Atom "Int" -> set [ Number 0; Number 1; Number 2 ]
    | Atom _ -> set [ Word "x"; Word "any other" ]
    | Constant(LInt n) -> set [ Number(int n) ]
    | Constant(LStr s) -> set [ Word s ]
    | Con(d, keys, parts) -> set (sets d keys parts)
    | Open(keys, _, further, _, _) ->
        let others = labels |> List.except (labelsOf keys)
        let chosen = others |> List.fold (fun all label -> all @ List.map (fun some -> label :: some) all) [ [] ]
        set [ for count in positionCount keys .. (if further = never then positionCount keys else Longest) do
                  for some in chosen do
                      let keys = keysOf count (List.sort (labelsOf keys @ some))
                      match partsAt keys t with
                      | Some parts -> yield! sets None keys parts
                      | None -> () ]
    | Union members -> members |> List.map meaning |> Set.unionMany
    | _ -> invalidArg (nameof t) $"{t}"

/// A type of at most this depth.
let rec private make (random: Random) (depth: int) : Ty =
    let part () = make random (depth - 1)
    let labels () = [ for label in [ "a"; "b" ] do if random.Next 3 = 0 then yield KLab label, part () ]
    let positions most = [ for i in 0 .. random.Next(most + 1) - 1 -> KPos i, part () ]
    /// The type of the other labels, of which 'meaning' lists every choice, so it has few values.
    let further () = [ Constant(LInt 0L); Constant(LStr "x"); Union [ Constant(LInt 0L); Constant(LInt 1L) ] ][random.Next 3]
    /// The labels that a set can lack, some of which it never has.
    let optional () = [ for label in [ "a"; "b"; "c" ] do if random.Next 3 = 0 then yield label, (if random.Next 3 = 0 then never else further ()) ]
    match (if depth = 0 then random.Next 8 else random.Next 20) with
    | 0 -> tInt
    | 1 -> tString
    | 2 -> Constant(LInt 0L)
    | 3 -> Constant(LInt 1L)
    | 4 -> Constant(LStr "x")
    | 5 -> never
    | 6 -> Con(Some leaf, [], [])
    | 7 -> action
    | 18 -> Where([ part (); Data ], [])
    | 19 -> Where([ part () ], [ Data ])
    | 8 -> let keys, parts = List.unzip (positions 2 @ labels ()) in Con(None, keys, parts)
    | 9 -> let keys, parts = List.unzip (positions 1 @ labels ()) in openSet keys parts (make random 0) never []
    | 15 -> let keys, parts = List.unzip (positions 2 @ labels ()) in openSet keys parts never (further ()) (optional ())
    | 16 -> let keys, parts = List.unzip (positions 1 @ labels ()) in openSet keys parts (Constant(LInt 0L)) (Constant(LInt(int64 (random.Next 2)))) (optional ())
    | 17 -> let keys, parts = List.unzip (positions 2 @ labels ()) in openSet keys parts never never (optional ())
    | 10 -> Con(Some box, [ KLab "value" ], [ part () ])
    | 11 -> Con(Some two, [ KPos 0; KPos 1 ], [ part (); part () ])
    | 12 -> Union [ part (); part () ]
    | 13 -> Where([ part (); part () ], [])
    | _ -> Where([ part () ], [ part () ])

[<Fact>]
let ``The answers about types agree with their values`` () =
    let algebra = Algebra(fun _ _ -> false)
    let random = Random 1
    let mutable fitting, meeting = 0, 0
    for _ in 1 .. 4000 do
        let a, b = make random 2, make random 2
        let inA, inB = meaning a, meaning b
        let check (question: string) (expected: bool) (actual: bool) =
            if expected <> actual then Assert.Fail $"{question} is {actual}, with {algebra.Show a} and {algebra.Show b}, written {a} and {b}."
        let same (operation: string) (expected: Set<Value>) (made: Ty) =
            if expected <> meaning made then
                Assert.Fail $"{operation} of {algebra.Show a} and {algebra.Show b} is {algebra.Show made}."
        check "IsEmpty" inA.IsEmpty (algebra.IsEmpty a)
        check "Fits" (Set.isSubset inA inB) (algebra.Fits(a, b))
        check "Meets" (not (Set.intersect inA inB).IsEmpty) (algebra.Meets(a, b))
        same "UnionOf" (Set.union inA inB) (algebra.UnionOf [ a; b ])
        same "Both" (Set.intersect inA inB) (algebra.Both(a, b))
        same "Without" (Set.difference inA inB) (algebra.Without(a, b))
        same "Members" inA (Union(algebra.Members a))
        check "Fits Data" (Set.forall isData inA) (algebra.Fits(a, Data))
        check "Meets Data" (Set.exists isData inA) (algebra.Meets(a, Data))
        same "Both with Data" (Set.filter isData inA) (algebra.Both(a, Data))
        same "Without Data" (Set.filter (isData >> not) inA) (algebra.Without(a, Data))
        check "Fits Data or the other" (inA |> Set.forall (fun v -> isData v || inB.Contains v)) (algebra.Fits(a, Union [ Data; b ]))
        if algebra.Fits(a, b) then fitting <- fitting + 1
        if algebra.Meets(a, b) then meeting <- meeting + 1
    // The types are not all alike.
    Assert.InRange(fitting, 200, 2000)
    Assert.InRange(meeting, 200, 3000)

[<Fact>]
let ``The answers about recursive types agree with their values`` () =
    let random = Random 1
    let mutable fitting, meeting = 0, 0
    for _ in 1 .. 500 do
        let algebra = Algebra(fun _ _ -> false)
        /// 'T0' to 'T3', each of which is a union of '#Leaf', of '#Box[Ti - Tj]', and of sets '#Two[Ti, Tj]'.
        let names = [ for i in 0 .. 3 -> Def.Create($"T{i}", []) ]
        let another () = random.Next names.Length
        let shapes = [ for _ in names -> [ for _ in 0 .. random.Next 4 -> random.Next 5, another (), another () ] ]
        let named i = App(names[i], [])
        for name, members in List.zip names shapes do
            name.Body <-
                Some(
                    Union
                        [ for kind, i, j in members do
                              match kind with
                              | 0 -> Con(Some leaf, [], [])
                              | 1 -> Con(Some box, [ KLab "value" ], [ Where([ named i ], [ named j ]) ])
                              | _ -> Con(Some two, [ KPos 0; KPos 1 ], [ named i; named j ]) ]
                )
        /// The names of which a value is, given the names of which its parts are.
        let holding (kind: int) (first: Set<int>) (second: Set<int>) =
            set [ for name, members in List.indexed shapes do
                      if members |> List.exists (fun (other, i, j) ->
                          min other 2 = kind
                          && match kind with
                             | 0 -> true
                             | 1 -> first.Contains i && not (first.Contains j)
                             | _ -> first.Contains i && second.Contains j) then
                          yield name ]
        // There are infinitely many values, but only so many answers to the question of which names a value is.
        let rec all (found: Set<Set<int>>) =
            let next =
                found
                + set [ yield holding 0 Set.empty Set.empty
                        for a in found do
                            yield holding 1 a Set.empty
                            for b in found do yield holding 2 a b ]
            if next = found then found else all next
        let values = all Set.empty
        let written () = String.Join("; ", [ for name in names -> $"{name.Name} = {algebra.Show name.Body.Value}" ])
        let check (question: string) (expected: bool) (actual: bool) =
            if expected <> actual then Assert.Fail $"{question} is {actual}, with {written ()}."
        for a in 0 .. names.Length - 1 do
            check $"IsEmpty T{a}" (values |> Set.forall (fun v -> not (v.Contains a))) (algebra.IsEmpty(named a))
            for b in 0 .. names.Length - 1 do
                check $"Fits (T{a}, T{b})" (values |> Set.forall (fun v -> not (v.Contains a) || v.Contains b)) (algebra.Fits(named a, named b))
                check $"Meets (T{a}, T{b})" (values |> Set.exists (fun v -> v.Contains a && v.Contains b)) (algebra.Meets(named a, named b))
                // What is made of recursive types has the values that it should have.
                let both, without = algebra.Both(named a, named b), algebra.Without(named a, named b)
                check $"T{a} & T{b}" true (algebra.Same(both, Where([ named a; named b ], [])))
                check $"T{a} - T{b}" true (algebra.Same(without, Where([ named a ], [ named b ])))
                check $"T{a} - T{b} | T{a} & T{b}" true (algebra.Same(Union [ without; both ], named a))
                for c in 0 .. names.Length - 1 do
                    let either = values |> Set.forall (fun v -> not (v.Contains a) || v.Contains b || v.Contains c)
                    check $"Fits (T{a}, T{b} | T{c})" either (algebra.Fits(named a, Union [ named b; named c ]))
                if a <> b && algebra.Fits(named a, named b) then fitting <- fitting + 1
                if a <> b && algebra.Meets(named a, named b) then meeting <- meeting + 1
    Assert.InRange(fitting, 200, 5000)
    Assert.InRange(meeting, 200, 5000)

[<Fact>]
let ``The time for names of names grows with their number`` () =
    let algebra = Algebra(fun _ _ -> false)
    /// 'T1 = (T0, T0) | #Box', 'T2 = (T1, T1) | #Box', and so on: written out, the last one has more than 2^64 parts.
    let nested () =
        [ 1 .. 64 ]
        |> List.fold (fun inner n ->
            let d = Def.Create($"T{n}", [])
            d.Body <- Some(Union [ Con(None, [ KPos 0; KPos 1 ], [ inner; inner ]); Con(Some box, [ KLab "value" ], [ inner ]) ])
            App(d, [])) tInt
    let a, b = nested (), nested ()
    Assert.True(algebra.Same(a, b))
    Assert.True(algebra.Meets(a, b))
    Assert.False(algebra.Fits(a, Con(None, [ KPos 0; KPos 1 ], [ b; b ])))

[<Fact>]
let ``The time for rows grows with their number`` () =
    let algebra = Algebra(fun _ _ -> false)
    let keys = [ for i in 0 .. 7 -> KPos i ]
    let zero, one = Constant(LInt 0L), Constant(LInt 1L)
    let all = Con(None, keys, [ for _ in keys -> Union [ zero; one ] ])
    let rows = [ for row in 0 .. 255 -> Con(None, keys, [ for i in 0 .. 7 -> if (row >>> i) % 2 = 0 then zero else one ]) ]
    Assert.True(algebra.Fits(all, Union rows))
    Assert.False(algebra.Fits(all, Union rows.Tail))

[<Fact>]
let ``The time for labels that can be left out grows with their number`` () =
    let algebra = Algebra(fun _ _ -> false)
    let labels = [ for i in 10 .. 49 -> KLab $"l{i}" ]
    /// A function with 40 labels, each with a default, and of the last label another type.
    let taking (last: Ty) =
        let parts = [ for label in labels -> if label = List.last labels then last else tString ]
        let input = openSet labels parts never tString []
        FunctionType([], [ { Input = input; Needs = noNeed; Output = tInt; Parameters = [ for key in labels -> { Key = key; Name = None; Optional = true } ] } ])
    let unknown = openSet [] [] never tString []
    Assert.True(algebra.Apply(taking tString, unknown).IsSome)
    Assert.True(algebra.Apply(taking tInt, unknown).IsNone)
    // With names, one position can be any of them, as those before it can be given by name.
    let keys = [ for i in 0 .. 19 -> KPos i ]
    let named =
        [ { Input = openSet keys [ for _ in keys -> tString ] tString tString []
            Needs = noNeed
            Output = tInt
            Parameters = [ for i, key in List.indexed keys -> { Key = key; Name = Some $"n{i}"; Optional = true } ] } ]
    Assert.True(algebra.Apply(FunctionType([], named), openSet [ KPos 0 ] [ tString ] never tString []).IsSome)
