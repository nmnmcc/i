// spec: 6.2, 6.4, 6.6
// expect: stop "panic: first"
// The items of the data of a call are worked out in the order written, also
// a spread after a position.
sum = (a : Int, b : Int, c : Int) { a + b + c }

second = () -> (Int, Int) { panic("second") }

main = () {
	sum(panic("first"), ..second())
	()
}
