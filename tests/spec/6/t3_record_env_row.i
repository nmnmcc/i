// spec: 4.1, 9.2
// expect: compile-error E0228

// A written need has each service once, also in the type of a field: the
// two `S` items are an error where they are written.
(
	main
)
S(A) = (A)
Bad = { (f = () <- (S(Int), S(String)) -> ()) }
use = (x : Bad) { x }

main = () { () }
