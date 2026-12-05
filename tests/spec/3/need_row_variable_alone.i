// spec: 3, 9.2
// expect: pass
// A need that is only a row variable is written `<- N`.
call : <N>(() <- N -> Int) <- N -> Int = (g) { g() }
main = () { assert(call(() { 3 }) == 3) }
