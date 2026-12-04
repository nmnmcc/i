// spec: 6.4
// expect: compile-error E0110
// old-syntax-check: E0110
// Data has positions or labels, not both.
main = () {
	value = (1, a = 2)
	value
}
