// spec: 7.1, 7.2
// expect: pass
// A constructor pattern may end with `..`; a conjunction keeps the whole
// value.
P = (a = Int, b = Int)
main = () {
	whole = P(a = x, ..) = P(a = 1, b = 2)
	assert(x == 1)
	assert(whole.b == 2)
	()
}
