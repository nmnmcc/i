// spec: 6.4
// expect: compile-error E0540
// A label before a spread that also has that label is a repeated key.
main = () {
	t = (a = 1)
	value = (b = 0, a = 2, ..t)
	value
}
