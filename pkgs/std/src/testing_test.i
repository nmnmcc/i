// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/arrays,
	std/clock,
	std/console,
	(show) = std/core,
	(raise) = std/failures,
	std/files,
	std/log,
	std/process,
	std/random,
	std/scopes,
	std/testing,
	std/time,
)

(
	an_assertion_says_what_it_expected,
	a_failure_that_is_expected_is_a_value,
	a_panic_that_is_expected_has_a_message,
	steps_share_what_the_test_made,
	each_test_has_a_world_of_its_own,
	time_passes_only_while_everything_waits,
	what_is_deferred_runs_when_the_test_ends,
	the_real_world_is_in_reach,
)

an_assertion_says_what_it_expected = () {
	testing.equal(testing.raises(() { testing.equal(1 + 1, 3) }), "Expected 3, but got 2.")
	testing.equal(testing.raises(() { testing.equal("a", "b") }), "Expected \"b\", but got \"a\".")
	testing.equal(testing.raises(() { testing.not_equal(1, 1) }), "Did not expect 1.")
	testing.equal(testing.raises(() { testing.check(1 > 2, "One is less than two.") }), "One is less than two.")
	testing.equal(testing.raises(() { testing.fail("stop") }), "stop")
	testing.not_equal(arrays.of(1, 2), arrays.of(2, 1))
}

a_failure_that_is_expected_is_a_value = () {
	testing.equal(testing.raises(() { raise((code = 7)) }), (code = 7))
	missing = testing.raises(() { testing.raises(() { 5 }) })
	testing.equal(missing, "Expected a failure, but got 5.")
}

a_panic_that_is_expected_has_a_message = () {
	testing.equal(testing.panics(() { panic("stop") }), "stop")
	testing.equal(testing.panics(() { arrays.at(arrays.of(1), 1) }), "Index 1 is out of range.")
	testing.equal(testing.raises(() { testing.panics(() { 5 }) }), "Expected a panic.")
	// A failure is no panic.
	testing.equal(testing.raises(() { testing.panics(() { raise((code = 7)) }) }), (code = 7))
	kept = console.capture("", () {
		testing.panics(() { scopes.ensure(() { panic("first") }, () { console.print("cleaned up") }) })
	})
	testing.equal((kept.value, kept.output), ("first", "cleaned up\n"))
}

steps_share_what_the_test_made = () {
	files.write("shared.txt", "0")
	testing.each(arrays.of(1, 2, 3), (n : Int) {
		files.append("shared.txt", show(n))
	})
	testing.step("the steps have run in their order", () { testing.equal(files.read("shared.txt"), "0123") })
}

each_test_has_a_world_of_its_own = () {
	testing.equal(files.list("."), arrays.of())
	testing.equal(process.arguments(), arrays.of())
	testing.equal(random.int(0, 1000), random.seeded(0, () { random.int(0, 1000) }))
	console.print("shown only if the test fails")
	log.warn("this as well")
}

time_passes_only_while_everything_waits = () {
	testing.equal(time.format(time.now()), "2000-01-01T00:00:00Z")
	clock.sleep(1500)
	testing.equal(clock.now(), 946684801500)
}

what_is_deferred_runs_when_the_test_ends = () {
	scopes.defer(() { console.print("released") })
}

the_real_world_is_in_reach = () {
	now = testing.real(() { clock.now() })
	testing.check(now > clock.now(), "The computer has the wrong time.")
}
