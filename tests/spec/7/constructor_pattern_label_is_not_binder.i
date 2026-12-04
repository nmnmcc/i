// spec: 7.1
// expect: compile-error E0201
// A label in a constructor pattern makes no name.
User = (name = String, age = Int)
main = () {
	User(name = n, age = _) = User(name = "Ada", age = 36)
	_ = n
	age
}
