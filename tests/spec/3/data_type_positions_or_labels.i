// spec: 3
// expect: compile-error E0110
// old-syntax-check: E0110
// A data type has positions or labels, not both.
x : (Int, a = Int) = (a = 2)
main = () { () }
