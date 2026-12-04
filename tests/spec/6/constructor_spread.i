// spec: 6.4, 6.7
// expect: pass
// `C(..v, label = e)` is an ordinary call whose data has a spread: a label
// written after the spread replaces that label of it, and a spread may come
// after a label too.
User = (age = Int, name = String)

Box(A) = (label = String, value = A)

main = () {
	u = User(age = 1, name = "ann")
	older = User(..u, age = 2)
	assert(older.age == 2)
	assert(older.name == "ann")
	renamed = User(name = "bob", ..(age = 3))
	assert(renamed.age == 3)
	b = Box(label = "n", value = 1)
	s = Box(..b, value = "one")
	assert(s.value == "one")
	assert(s.label == "n")
	()
}
