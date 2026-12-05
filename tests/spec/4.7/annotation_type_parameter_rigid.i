// spec: 4.6, 4.7
// expect: compile-error E0501

// A value is checked against a polymorphic type written as its annotation
// with each type parameter as a rigid type. `(x) { 1 }` gives `1`, which is
// not every type `A`, so it does not have the type `<A>(A) -> A`. On a
// function expression, `<A>` is flexible: `<A>(x : A) -> A { 1 }` is correct.
f : <A>(A) -> A = (x) { 1 }

main = () { () }
