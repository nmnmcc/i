// spec: 3, 4.3, 4.7
// expect: compile-error E0532
// An alias pattern `T(P1, …) = v` is not in the language, also when the
// head does not fit the type of `v` (§4.3).
Box(A) = (A)

value : Int = 1

Box(_) = value
