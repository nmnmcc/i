// spec: 6.12, 4.6
// expect: compile-error E0501

// The type of a chain is one function type, from the union of its parameters
// to the union of its results. An intersection of the branch types is not
// that type: the error says to write `(Up | Down) -> { 1 | "a" }`.
Up = ()
Down = ()
k : { (Up) -> 1 } & { (Down) -> "a" } = (Up()) { 1 } & (Down()) { "a" }

main = () { () }
