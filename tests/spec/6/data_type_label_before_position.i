// spec: 3
// expect: compile-error E0110
// old-syntax-check: E0110
// Positions come before labels in a data type.
f = (p : (a = Int, Int)) { p.a }
main = () { () }
