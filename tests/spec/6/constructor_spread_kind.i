// spec: 6.4, 6.7
// expect: compile-error E0110
// The data of a constructor call has positions or labels, not both: a
// spread of positions does not go with labels.
User = (age = Int, name = String)

main = () {
	t = (1, "ann")
	u = User(age = 1, ..t)
	u.age
}
