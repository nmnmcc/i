// spec: 4.1, 4.8
// expect: compile-error E0512
(
	main
)

main = () {
	value = (age = 1)
	value.name
}
