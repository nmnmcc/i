// spec: 3, 9.2
// expect: compile-error E0107
// old-syntax-check: E0107
// A need that is only a row variable is written `<- N`, not `<- (..N)`.
call : <N>(() <- N -> Int) <- (..N) -> Int = (g) { g() }
main = () { () }
