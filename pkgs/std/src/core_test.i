// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/arrays,
	(compare, hash, if, not, show, to_float, to_int) = std/core,
	std/lists,
	std/math,
	(#None, #Some, Option) = std/options,
	std/testing,
)

(
	only_the_chosen_expression_is_evaluated,
	values_are_written_as_source_text,
	values_have_an_order,
	values_of_several_kinds_have_an_order,
	a_long_list_is_compared,
	functions_have_no_order,
	equal_values_have_equal_hashes,
	numbers_are_converted,
)

only_the_chosen_expression_is_evaluated = () {
	n = arrays.length(arrays.of(1))
	testing.equal(@if(n == 1, "one", panic("not chosen")), "one")
	testing.equal(@if(n == 2, panic("not chosen"), "other"), "other")
	testing.equal(not(#True()), #False())
	testing.equal(not(#False()), #True())
}

values_are_written_as_source_text = () {
	testing.equal(show(1), "1")
	testing.equal((show(-1.0), show(0.1), show(1.0e30), show(1.5e-7)), ("-1.0", "0.1", "1.0e30", "1.5e-7"))
	testing.equal(show("a \"b\"\n\\\u{0}\u{7f}"), "\"a \\\"b\\\"\\n\\\\\\u{0}\\u{7f}\"")
	testing.equal(show(()), "()")
	testing.equal(show((1, "a")), "(1, \"a\")")
	testing.equal(show((b = 1, a = #True())), "(a = #True(), b = 1)")
	testing.equal(show(#Some(arrays.of(1, 2))), "#Some(arrays.of(1, 2))")
	testing.equal(show(lists.of_array(arrays.of(1, 2))), "#Cons(1, #Cons(2, #Nil()))")
}

values_have_an_order = () {
	testing.equal(compare(1, 2), -1)
	testing.equal(compare("b", "a"), 1)
	testing.equal(compare("a", "a"), 0)
	// By code unit, so all capitals are before all small letters.
	testing.equal(compare("Z", "a"), -1)
	testing.equal(compare(1.5, 0.5), 1)
	testing.equal(compare(#False(), #True()), -1)
	testing.equal(compare((), ()), 0)
	testing.equal(compare((1, "b"), (1, "a")), 1)
	testing.equal(compare(arrays.of(1, 2), arrays.of(1, 2)), 0)
	testing.equal(compare(arrays.of(1), arrays.of(1, 2)), -1)
	testing.equal(compare(arrays.of(2), arrays.of(1, 2)), 1)
	none : Option[Int] = #None()
	testing.equal(compare(none, #Some(0)), -1)
}

// The keys of a map can be of several kinds.
values_of_several_kinds_have_an_order = () {
	mixed : Array[Int | Float | String | Array[Int] | (Int, Int)] = arrays.of("a", (1, 2), arrays.of(1), 2, 1.5, 1, "A")
	sorted = arrays.sort(mixed)
	testing.equal(sorted, arrays.of(1, 1.5, 2, "A", "a", (1, 2), arrays.of(1)))
	testing.equal(arrays.sort(arrays.reverse(mixed)), sorted)
	// An Int and a Float are never equal.
	testing.equal((compare(one(1), one(1.0)), compare(one(1.0), one(1))), (-1, 1))
}

one = (value : Int | Float) -> Int | Float { value }

a_long_list_is_compared = () {
	long = lists.range(0, 100000)
	testing.equal(compare(long, long), 0)
	testing.equal(compare(long, lists.range(0, 100001)), -1)
}

functions_have_no_order = () {
	same = (x : Int) { x }
	testing.equal(testing.panics(() { compare(same, same) }), "These values have no order.")
}

equal_values_have_equal_hashes = () {
	testing.equal(hash((1, "a")), hash((1, "a")))
	testing.equal(hash((a = 1, b = 2)), hash((b = 2, a = 1)))
	testing.not_equal(hash(1), hash(2))
	// The same in every run.
	testing.equal(hash("i"), hash("" <> "i"))
}

numbers_are_converted = () {
	testing.equal(to_float(3), 3.0)
	testing.equal(to_int(3.9), 3)
	testing.equal(to_int(-3.9), -3)
	testing.check(testing.panics(() { to_int(1.0e19) }) != "", "It says something.")
	testing.check(testing.panics(() { to_int(math.nan) }) != "", "It says something.")
}
