// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(if, show) = std/core,
	std/data/schemas,
	(raise) = std/failures,
	(#Network) = std/host,
	(#Clock) = std/system/clock,
	std/system/console,
	(#Files) = std/system/files,
	(#Log) = std/system/log,
	(#Process) = std/system/process,
	std/system/random,
	std/system/time,
	std/testing,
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
	a_property_finds_the_simplest_failure,
	a_property_holds_for_every_value,
	a_property_leaves_out_what_the_test_skips,
	a_property_that_fails_once_is_reported,
	a_step_that_still_runs_without_a_limit_did_not_end,
)

an_assertion_says_what_it_expected = () {
	testing.equal(testing.raises(() { testing.equal(1 + 1, 3) }), "Expected 3, but got 2.")
	testing.equal(testing.raises(() { testing.equal("a", "b") }), "Expected \"b\", but got \"a\".")
	testing.equal(testing.raises(() { testing.not_equal(1, 1) }), "Did not expect 1.")
	testing.contains("a list of words", "list")
	testing.equal(
		testing.raises(() { testing.contains("abc", "d") }),
		"Expected \"abc\" to contain \"d\".",
	)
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
	testing.equal(testing.panics(() { arrays.at(arrays.of(1), 1) }), "arrays.at: the index 1 is out of range.")
	testing.equal(testing.raises(() { testing.panics(() { 5 }) }), "Expected a panic.")
	// A failure is no panic.
	testing.equal(testing.raises(() { testing.panics(() { raise((code = 7)) }) }), (code = 7))
	kept = console.capture("", () {
		testing.panics(() { scopes.ensure(() { panic("first") }, () { console.print("cleaned up") }) })
	})
	testing.equal((kept.value, kept.output), ("first", "cleaned up\n"))
}

steps_share_what_the_test_made = () <- (files : #Files) {
	files.write("shared.txt", "0")
	testing.each(arrays.of(1, 2, 3), (n) {
		files.append("shared.txt", show(n))
	})
	testing.step("the steps have run in their order", () { testing.equal(files.read("shared.txt"), "0123") })
}

each_test_has_a_world_of_its_own = () <- (process : #Process, log : #Log, files : #Files) {
	testing.equal(files.list("."), arrays.of())
	testing.equal(process.arguments(), arrays.of())
	console.print("shown only if the test fails")
	log.warn("this as well")
}

time_passes_only_while_everything_waits = () <- (clock : #Clock) {
	testing.equal(time.format(time.now()), "2000-01-01T00:00:00Z")
	clock.sleep(1500)
	testing.equal(clock.now(), 946684801500)
}

what_is_deferred_runs_when_the_test_ends = () {
	scopes.defer(() { console.print("released") })
}

the_real_world_is_in_reach = () <- (clock : #Clock) {
	now = testing.real(() <- (clock : #Clock) { clock.now() })
	testing.check(now > clock.now(), "The computer shows " <> show(now) <> " ms, a time before the year 2000.")
}

// What a property that fails writes, with the random numbers of seed 0.
property_output = [A, E](
	schema : schemas.#Schema[A],
	body   : (A) <- (testing.#Test, random.#Random, #Fail[E]) -> (),
) <- (_ : testing.#Test, _ : random.#Random) -> String {
	console.capture("", () { random.seeded(0, () { testing.raises(() { testing.property(schema, body) }) }) }).output
}

numbers = schemas.array(schemas.int)

a_property_finds_the_simplest_failure = () {
	testing.equal(property_output(schemas.int, (n) { testing.check(n < 1000, show(n) <> " is too great.") }), "With 1000\n")
	testing.equal(property_output(schemas.int, (n) { testing.check(n >= 0, show(n) <> " is negative.") }), "With -1\n")
	testing.equal(property_output(numbers, (xs) { testing.equal(arrays.sort(xs), xs) }), "With arrays.of(1, 0)\n")
	testing.equal(
		property_output(numbers, (xs) { testing.check(arrays.length(xs) < 3, show(xs) <> " is too long.") }),
		"With arrays.of(0, 0, 0)\n",
	)
	testing.equal(property_output(schemas.string, (text) { testing.not_equal(text, text <> "") }), "With \"\"\n")
	record = @schemas.of((name = schemas.string, sizes = numbers))
	testing.equal(
		property_output(record, (one) { testing.check(arrays.sum(one.sizes) < 7, "The sizes of " <> show(one) <> " add up.") }),
		"With (name = \"\", sizes = arrays.of(7))\n",
	)
	// The choices of the body are made simpler as well.
	kept = console.capture("", () {
		testing.raises(() {
			testing.property(numbers, (xs) {
				index = random.int(0, 100)
				console.print("index " <> show(index))
				testing.check(index < 50 || arrays.is_empty(xs), "The index " <> show(index) <> " is 50 or more.")
			})
		})
	})
	testing.equal(kept.output, "With arrays.of(0)\nindex 50\n")
	kept_panic = console.capture("", () {
		testing.panics(() { testing.property(schemas.int, (n) { testing.equal(arrays.at(arrays.of(0), n), 0) }) })
	})
	message = "arrays.at: the index 1 is out of range."
	testing.equal((kept_panic.value, kept_panic.output), (message, "With 1\n"))
}

a_property_holds_for_every_value = () {
	count = [A](schema : schemas.#Schema[A], runs : Int) -> Int {
		states.run(0, () <- (count : states.#State[Int]) {
			testing.property(schema, (_) {
				_ = count.update((n) { n + 1 })
				()
			}, runs = runs)
		}).1
	}
	testing.equal((count(schemas.int, 100), count(numbers, 7)), (100, 7))
}

a_property_leaves_out_what_the_test_skips = () {
	testing.property(schemas.int, (n) {
		@if(n % 2 == 0, (), testing.skip("It is odd."))
		testing.not_equal(n % 2, 1)
	})
}

// Whether it fails depends on something else than the value.
a_property_that_fails_once_is_reported = () {
	(message, _) = states.run(0, () <- (count : states.#State[Int]) {
		testing.raises(() {
			testing.property(schemas.bool, (_) {
				@if(count.update((n) { n + 1 }) == 5, testing.fail("now"), ())
			})
		})
	})
	testing.equal(message, "It failed for this value, but not when it was repeated: now")
}

// The runner of 'i test' runs here inside a test, with a case that ends while one of its steps still sleeps.
a_step_that_still_runs_without_a_limit_did_not_end = () <- (_ : #Foreign) {
	case = testing.case("a_test/leaves_a_step", "", () <- (clock : #Clock) {
		scopes.run(() {
			_ = tasks.start(() { testing.step("sleeps", () { clock.sleep(1000) }) })
			clock.sleep(1)
		})
	})
	report = testing.real(() <- (_ : #Network) {
		console.capture("", () { process.fixed(arrays.of("--timeout=0"), arrays.of(), () { testing.main(arrays.of(case)) }) })
	})
	testing.equal(report.value, 1)
	testing.contains(report.output, "    It did not end.\n")
}
