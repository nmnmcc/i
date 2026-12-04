// spec: 6.11
// expect: compile-error E0110
// old-syntax-check: E0110
// A parameter group has positions or labels, not both.
f = (a, b = c) { a + c }
main = () { () }
