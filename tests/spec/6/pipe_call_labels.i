// spec: 6.9
// expect: compile-error E0110
// old-syntax-check: E0110
// A pipe puts its left side at position 0, so the call after `|>` takes
// positions, not labels.
move = (x = a, y = b) { a + b }
main = () {
	value = 1 |> move(y = 2)
	value
}
