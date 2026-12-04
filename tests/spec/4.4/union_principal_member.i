// spec: 4.4, 4.7
// expect: compile-error E0504

// `[1]` is in `{ A | List(A) }` both with `A = Int` and with `A = List(Int)`.
// Neither typing is an instance of the other, so there is no principal type.
// The solver must say so (§4.7), and not take the member `List(A)` because
// it has the type constructor of the value.
both = <A>(x : { A | List(A) }) -> List(A) { [] }
r : List(List(Int)) = both([1])
