// spec: 7.3, 4.8
// expect: compile-error E0501

// A literal pattern has its literal type also where it is fitted, so a
// binding does not test a value: `"a" = s` with `s : String` is a type
// error, as `x : "a" = s` is (SA4). To test the value, write a match.
f = (s : String) {
	"a" = s
	1
}

main = () { assert(f("a") == 1) }
