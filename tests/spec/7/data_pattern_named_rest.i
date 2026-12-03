// spec: 7.1
// expect: compile-error E0107
// old-syntax-check: E0107
// A rest has no name: to keep the whole value, name the whole pattern.
P = (a = Int, b = Int)
first = (P(a = x, ..r)) { x }
main = () { () }
