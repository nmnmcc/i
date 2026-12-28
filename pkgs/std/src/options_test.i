// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(not) = std/core,
	(raise) = std/failures,
	(#None, #Some, Option) = std/options,
	std/testing,
)

(
	an_option_has_a_value_or_not,
	a_value_stands_in,
	values_are_changed,
	an_empty_option_calls_nothing,
	each_calls_its_action_with_the_value,
)

none : Option[Int] = #None()

an_option_has_a_value_or_not = () {
	testing.check(options.is_some(#Some(1)), "'is_some' does not hold for #Some(1).")
	testing.check(not(options.is_none(#Some(1))), "'is_none' holds for #Some(1).")
	testing.check(options.is_none(none), "'is_none' does not hold for #None().")
	testing.check(not(options.is_some(none)), "'is_some' holds for #None().")
	testing.equal(options.or_panic(#Some(1)), 1)
	testing.equal(testing.panics(() { options.or_panic(none) }), "options.or_panic: the option is empty.")
	testing.equal((options.to_array(#Some(1)), options.to_array(none)), (arrays.of(1), arrays.of()))
}

a_value_stands_in = () {
	testing.equal((options.default_value(#Some(1), 5), options.default_value(none, 5)), (1, 5))
	testing.equal(options.default_with(none, () { 5 }), 5)
	testing.equal((options.or_else(#Some(1), #Some(2)), options.or_else(none, #Some(2))), (#Some(1), #Some(2)))
}

values_are_changed = () {
	testing.equal(options.map(#Some(2), (x) { x + 1 }), #Some(3))
	testing.equal(options.flat_map(#Some(2), (_) { none }), none)
	keep = (value : Int) { value > 1 }
	testing.equal(options.filter(#Some(2), keep), #Some(2))
	testing.equal(options.filter(#Some(1), keep), #None())
	testing.equal(options.filter(none, keep), #None())
}

an_empty_option_calls_nothing = () {
	testing.equal(options.map(none, (_) -> Int { panic("options_test.map: called.") }), none)
	testing.equal(options.flat_map(none, (_) -> Option[Int] { panic("options_test.flat_map: called.") }), none)
	testing.equal(options.default_with(#Some(1), () -> Int { panic("options_test.default_with: called.") }), 1)
	options.each(none, (_) { panic("options_test.each: called.") })
}

each_calls_its_action_with_the_value = () {
	testing.equal(testing.raises(() { options.each(#Some(3), raise) }), 3)
}
