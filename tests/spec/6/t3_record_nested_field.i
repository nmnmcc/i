// spec: 4.1, 4.8
// expect: pass
(
	main
)
User = (name = String)

main = () {
	a = (user = User(name = "Ada"))
	b = (..a, age = 36)
	assert(b.user.name == "Ada")
	()
}
