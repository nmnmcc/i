// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(not) = std/core,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some) = std/options,
	(#Error, #Ok, Result) = std/results,
	std/testing,
)

(
	a_result_is_a_success_or_a_failure,
	a_value_stands_in,
	values_and_errors_are_changed,
	results_become_options_and_failures,
	results_are_collected,
)

good : Result[Int, String] = #Ok(2)
bad : Result[Int, String] = #Error("no")

a_result_is_a_success_or_a_failure = () {
	testing.check(results.is_ok(good), "'is_ok' does not hold for a success.")
	testing.check(not(results.is_error(good)), "'is_error' holds for a success.")
	testing.check(results.is_error(bad), "'is_error' does not hold for a failure.")
	testing.check(not(results.is_ok(bad)), "'is_ok' holds for a failure.")
	testing.equal(results.or_panic(good), 2)
	testing.equal(results.error_or_panic(bad), "no")
	testing.equal(testing.panics(() { results.or_panic(bad) }), "results.or_panic: the result is an error: \"no\"")
	testing.equal(testing.panics(() { results.error_or_panic(good) }), "results.error_or_panic: the result is a success.")
}

a_value_stands_in = () {
	testing.equal((results.default_value(good, 5), results.default_value(bad, 5)), (2, 5))
	testing.equal((results.default_with(good, strings.length), results.default_with(#Error("abc"), strings.length)), (2, 3))
}

values_and_errors_are_changed = () {
	testing.equal((results.map(good, (x) { x + 1 }), results.map(bad, (x) { x + 1 })), (#Ok(3), #Error("no")))
	exclaim = (e : String) { e <> "!" }
	testing.equal((results.map_error(good, exclaim), results.map_error(bad, exclaim)), (#Ok(2), #Error("no!")))
	testing.equal((results.flat_map(good, (_) { bad }), results.flat_map(bad, (_) { good })), (bad, bad))
}

results_become_options_and_failures = () {
	testing.equal((results.to_option(good), results.to_option(bad)), (#Some(2), #None()))
	testing.equal((results.from_option(#Some(2), "no"), results.from_option(#None(), "no")), (good, bad))
	testing.equal(results.or_raise(good), 2)
	testing.equal(testing.raises(() { results.or_raise(bad) }), "no")
	testing.equal((catch(() { 1 }), catch(() { raise("x") })), (#Ok(1), #Error("x")))
}

results_are_collected = () {
	testing.equal(results.collect(arrays.of(good, #Ok(3))), #Ok(arrays.of(2, 3)))
	testing.equal(results.collect(arrays.of(good, bad, #Error("later"))), #Error("no"))
	testing.equal(results.collect(arrays.of()), #Ok(arrays.of()))
}
