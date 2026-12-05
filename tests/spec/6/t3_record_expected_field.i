// spec: 4.1, 4.8
// expect: pass
(
	main
)
User = (name = String)
Cfg = { (cb = (User) -> String, n = Int) }

main = () {
	base : Cfg = (cb = (u) { u.name }, n = 0)
	next : Cfg = (..base, cb = (u) { u.name })
	assert(next.cb(User(name = "Ada")) == "Ada")
	()
}
