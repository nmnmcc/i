// spec: 6.4
// expect: compile-error E0110
// A spread gives the parts of its value, which must be of the same kind as
// the other items.
main = () {
	t = (a = 1)
	value = (0, ..t)
	value
}
