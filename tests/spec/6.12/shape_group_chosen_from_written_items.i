// spec: 6.12, 6.6
// expect: compile-error E0550

// The shape group of a call is chosen from its written items, before any
// type is known. So a call of a name with more than one shape group does
// not take a spread, even one whose keys are known: write the items.
g = (a : Int) { a } & (a : Int, b : Int) { a + b }

main = () {
	t = (1, 2)
	assert(g(..t) == 3)
	()
}
