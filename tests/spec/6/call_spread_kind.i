// spec: 6.4, 6.6
// expect: compile-error E0110
// The data of a call has positions or labels, not both: a spread gives the
// parts of its value, which must be of the same kind as the other items.
sum = (a : Int, b : Int) { a + b }

main = () {
	t = (b = 1)
	sum(0, ..t)
	()
}
