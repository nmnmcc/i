// spec: 4.4, 4.7
// expect: pass

// There is no choice to make when a member takes the value with no new
// bound, or when only one member can take it.
first = <A>(x : { A | List(Int) }) -> Int { 1 }
both = <A>(x : { A | List(A) }) -> Int { 2 }

main = () {
	// `List(Int)` takes `[1]` with no new bound.
	assert(first([1]) == 1)
	// Only `A` takes a String, and only `A` takes a list of strings.
	assert(first("s") == 1)
	assert(first(["s"]) == 1)
	assert(both("s") == 2)
}
