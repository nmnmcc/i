// spec: 7.1
// expect: compile-error E0107
// old-syntax-check: E0107
// A data pattern lists every key: only a constructor pattern may end with
// `..`.
first = (p : (Int, Int)) {
	(x, ..) = p
	x
}
main = () { () }
