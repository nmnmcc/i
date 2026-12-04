// spec: 6.2, 6.4
// expect: stop "panic: first"
// The items of data are worked out in the order written, also a spread
// after a position.
second = () -> (Int, Int) { panic("second") }

main = () {
	(panic("first"), ..second())
	()
}
