// spec: 6.8
// expect: compile-error E0107
// old-syntax-check: E0107
// A service pattern has at most one rest.
Clock = (now = () -> Int)
f = <M, N>() <- (..a : M, c : Clock, ..b : N) -> Int { c.now() }
main = () { () }
