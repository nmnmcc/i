// spec: 3, 4.3, 4.7
// expect: compile-error E0532
// An alias pattern `T(P1, …) = v` is not in the language: the head of a
// type definition is its parameters (§4.3). Write `T = v`.
Box(A) = (A)

value : Box(Int) = Box(1)

Box(Int) = value
