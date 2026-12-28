// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(if) = std/core,
	std/failures,
	(#Error, #Ok) = std/results,
	std/testing,
)

(
	a_failure_is_caught,
	each_failure_reaches_its_catch,
	or_panic_stops_the_program_only_for_a_failure,
	a_failure_after_its_catch_panics,
	many_failures_are_caught,
)

a_failure_is_caught = () {
	testing.equal(failures.catch(() { 1 }), #Ok(1))
	testing.equal(failures.catch(() { failures.raise((code = 7)) }), #Error((code = 7)))
	testing.equal(
		failures.catch(() {
			arrays.map(arrays.of(1, 2, 3), (x : Int) { @if(x > 1, failures.raise(x), x) })
		}),
		#Error(2),
	)
}

each_failure_reaches_its_catch = () {
	found = failures.catch(() {
		inner = failures.catch(() { failures.raise("inner") })
		failures.raise((inner = inner, outer = "outer"))
	})
	testing.equal(found, #Error((inner = #Error("inner"), outer = "outer")))
	// The service of the outer 'catch' is reached from the inside of another one.
	passed = failures.catch(() <- (outer : #Fail[Int]) -> Int {
		_ = failures.catch(() <- (_ : #Fail[String]) -> Int { outer.raise(5) })
		0
	})
	testing.equal(passed, #Error(5))
}

or_panic_stops_the_program_only_for_a_failure = () {
	testing.equal(failures.or_panic(() { 1 }), 1)
	testing.equal(testing.panics(() { failures.or_panic(() { failures.raise((code = 7)) }) }), "(code = 7)")
}

a_failure_after_its_catch_panics = () {
	later = failures.catch(() <- (fail : #Fail[String]) -> () -> Never { () { fail.raise("late") } })
	testing.equal(
		testing.panics(() { results.or_panic(later)() }),
		"failures.catch: a failure was raised after the 'catch' that handles it returned.",
	)
}

many_failures_are_caught = () {
	caught = arrays.count(arrays.range(0, 1000), (n : Int) { failures.catch(() { failures.raise(n) }) == #Error(n) })
	testing.equal(caught, 1000)
}
