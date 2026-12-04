// spec: 4.3
// expect: compile-error E0239

// The written members of a sum are told apart by type tests and patterns, so
// two members with one type constructor are an error at the definition.
Wrap(A) = (A)
S = Wrap(Int) | Wrap(String)

main = () { () }
