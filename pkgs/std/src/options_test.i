// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(raise) = std/failures,
	(#None, #Some, Option) = std/options,
	std/testing,
)

(
	an_option_has_a_value_or_not,
	a_value_stands_in,
	values_are_changed,
	an_empty_option_calls_nothing,
	only_a_value_is_used,
)

none : Option[Int] = #None()

an_option_has_a_value_or_not = () {
	testing.equal((options.is_some(#Some(1)), options.is_none(#Some(1))), (#True(), #False()))
	testing.equal((options.is_some(none), options.is_none(none)), (#False(), #True()))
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
	testing.equal((options.filter(#Some(2), (x) { x > 1 }), options.filter(#Some(2), (x) { x > 2 })), (#Some(2), #None()))
}

an_empty_option_calls_nothing = () {
	testing.equal(options.map(none, (_) -> Int { panic("called") }), none)
	testing.equal(options.flat_map(none, (_) -> Option[Int] { panic("called") }), none)
	testing.equal(options.default_with(#Some(1), () -> Int { panic("called") }), 1)
	options.each(none, (_) { panic("called") })
}

only_a_value_is_used = () {
	testing.equal((options.or_else(#Some(1), #Some(2)), options.or_else(#None(), #Some(2))), (#Some(1), #Some(2)))
	keep = (value : Int) { value > 1 }
	testing.equal((options.filter(#Some(1), keep), options.filter(#Some(2), keep), options.filter(#None(), keep)), (#None(), #Some(2), #None()))
	testing.equal(testing.raises(() { options.each(#Some(3), (value) { raise(value) }) }), 3)
	options.each(#None(), (_ : Int) { testing.fail("There is no value.") })
}
