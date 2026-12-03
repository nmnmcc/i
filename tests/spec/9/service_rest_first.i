// spec: 6.8, 9.2
// expect: pass
// `..env : N` may be any item of a service pattern, and `..e` any item of
// provided data.
Clock = (now = () -> Int)
Log = (write = (String) -> ())
f = <N>() <- (..env : N, c : Clock) -> Int { c.now() }
g = () <- (c : Clock) -> Int { c.now() }
main = () {
	assert({ f() <- (Clock(now = () { 7 })) } == 7)
	s = (Log(write = (t) { () }))
	assert({ g() <- (..s, Clock(now = () { 8 })) } == 8)
}
