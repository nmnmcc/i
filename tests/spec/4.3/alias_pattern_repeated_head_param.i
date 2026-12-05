// spec: 3, 4.3, 4.7
// expect: compile-error E0532
// An alias pattern `T(P1, …) = v` is not in the language: the head of a
// type definition is its parameters (§4.3). Name a part with `T = v` over
// a binding that reads it.
Pair(A) = { (A, A) }

value : (Int, Int) = (1, 2)

Pair(Item) = value
