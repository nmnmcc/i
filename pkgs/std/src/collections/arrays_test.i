// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	(compare, if, not, show) = std/core,
	std/data/math,
	std/data/schemas,
	std/data/strings,
	(raise) = std/failures,
	(#None, #Some) = std/options,
	std/system/random,
	std/testing,
)

(
	arrays_are_made,
	an_array_cannot_be_too_large_or_negative,
	elements_are_read_by_index,
	each_element_is_changed,
	elements_are_visited_in_order,
	elements_are_combined,
	traversals_stop_at_the_first_failure,
	traversals_are_tail_recursive,
	elements_are_found,
	arrays_are_joined,
	parts_are_taken,
	parts_are_taken_by_a_condition,
	an_array_does_not_change,
	elements_are_sorted,
	a_long_array_is_sorted,
	elements_are_grouped,
	arrays_are_paired,
	consecutive_elements_are_grouped,
	numbers_are_added,
	a_sum_outside_the_range_of_int_stops_the_program,
	extremes_are_found,
	a_failure_in_a_function_is_raised,
	arrays_follow_their_laws,
	sorting_keeps_the_order_of_equals,
	the_greatest_by_a_key_is_found,
)

arrays_are_made = () {
	testing.equal(arrays.range(1, 4), arrays.of(1, 2, 3))
	testing.equal(arrays.range(4, 1), arrays.of())
	testing.equal(arrays.range(math.max_int - 1, math.max_int), arrays.of(math.max_int - 1))
	testing.equal(arrays.init(3, (i) { i * i }), arrays.of(0, 1, 4))
	testing.equal(arrays.repeat("a", 2), arrays.of("a", "a"))
}

an_array_cannot_be_too_large_or_negative = () {
	negative = testing.panics(() { arrays.init(-1, (i) { i }) })
	testing.equal(negative, "arrays.init: an array cannot have -1 elements.")
	huge = testing.panics(() { arrays.range(math.min_int, math.max_int) })
	testing.equal(huge, "arrays.range: an array cannot have 18446744073709551615 elements.")
}

elements_are_read_by_index = () {
	xs = arrays.of(5, 6, 7)
	testing.equal(arrays.length(xs), 3)
	testing.check(not(arrays.is_empty(xs)), "'is_empty' holds for " <> show(xs) <> ".")
	testing.check(arrays.is_empty(arrays.of()), "'is_empty' does not hold for an empty array.")
	testing.equal(arrays.at(xs, 2), 7)
	testing.equal(arrays.get(xs, 0), #Some(5))
	testing.each(arrays.of(-1, 3, math.max_int, math.min_int), (index : Int) {
		testing.equal(arrays.get(xs, index), #None())
	})
	testing.equal(testing.panics(() { arrays.at(xs, 3) }), "arrays.at: the index 3 is out of range.")
	testing.equal(testing.panics(() { arrays.at(xs, -1) }), "arrays.at: the index -1 is out of range.")
	testing.equal(arrays.first(xs), #Some(5))
	testing.equal(arrays.last(xs), #Some(7))
	empty : Array[Int] = arrays.of()
	testing.equal(arrays.first(empty), #None())
	testing.equal(arrays.last(empty), #None())
}

each_element_is_changed = () {
	xs = arrays.of(1, 2, 3)
	testing.equal(arrays.map(xs, (x) { x * x }), arrays.of(1, 4, 9))
	testing.equal(arrays.map_indexed(xs, (i, x) { i * x }), arrays.of(0, 2, 6))
	testing.equal(arrays.filter(xs, (x) { x % 2 == 1 }), arrays.of(1, 3))
	testing.equal(arrays.choose(arrays.of("1", "a", "3"), strings.parse_int), arrays.of(1, 3))
	testing.equal(arrays.flat_map(xs, (x) { arrays.repeat(x, x - 1) }), arrays.of(2, 3, 3))
	testing.equal(arrays.indexed(arrays.of("a", "b")), arrays.of((0, "a"), (1, "b")))
}

elements_are_visited_in_order = () {
	seen = coroutines.collect((emit : ((Int, String)) -> ()) {
		arrays.each_indexed(arrays.of("a", "b"), (index, text) { emit((index, text)) })
	})
	testing.equal(seen, arrays.of((0, "a"), (1, "b")))
}

elements_are_combined = () {
	words = arrays.of("a", "b", "c")
	join = (all : String, one : String) { all <> one }
	testing.equal(arrays.fold(words, "", join), "abc")
	testing.equal(arrays.fold_back(words, "", join), "cba")
	testing.equal(arrays.scan(arrays.of(1, 2, 3), 0, (s, x) { s + x }), arrays.of(0, 1, 3, 6))
	testing.equal(arrays.reduce(words, join), #Some("abc"))
	testing.equal(arrays.reduce(arrays.of(), join), #None())
}

traversals_stop_at_the_first_failure = () {
	input = arrays.of("a", "b", "c", "d")
	seen = coroutines.collect((emit : (String) -> ()) {
		keep = (x : String) {
			emit(x)
			@if(x == "c", raise("stop"), #True())
		}
		step = (before : String, x : String) { @if(keep(x), before <> x, before) }
		testing.equal(testing.raises(() { arrays.filter(input, keep) }), "stop")
		testing.equal(testing.raises(() { arrays.fold(input, "", step) }), "stop")
		testing.equal(testing.raises(() { arrays.scan(input, "", step) }), "stop")
	})
	testing.equal(seen, arrays.concat(arrays.repeat(arrays.take(input, 3), 3)))
}

traversals_are_tail_recursive = () {
	empty = arrays.of[Int]()
	add = (x : Int, y : Int) { x + y }
	testing.equal(arrays.scan(empty, 7, add), arrays.of(7))
	testing.equal(arrays.fold(empty, 7, add), 7)
	testing.equal(arrays.filter(empty, (_) { panic("unexpected element") }), empty)
	input = arrays.range(1, 100001)
	evens = arrays.filter(input, (x) { x % 2 == 0 })
	states = arrays.scan(evens, 0, add)
	testing.equal(arrays.length(states), 50001)
	testing.equal(arrays.at(states, 50000), 2500050000)
	testing.equal(arrays.fold(input, 0, add), 5000050000)
	testing.equal(arrays.at(input, 0), 1)
}

elements_are_found = () {
	xs = arrays.of(1, 2, 3, 2)
	testing.equal(arrays.find(xs, (x) { x > 1 }), #Some(2))
	testing.equal(arrays.find(xs, (x) { x > 3 }), #None())
	testing.equal(arrays.find_index(xs, (x) { x == 2 }), #Some(1))
	testing.check(arrays.exists(xs, (x) { x == 3 }), "No element of " <> show(xs) <> " is 3.")
	testing.check(not(arrays.all(xs, (x) { x > 1 })), "Every element of " <> show(xs) <> " is greater than 1.")
	testing.check(arrays.all(arrays.of(), (_ : Int) { #False() }), "Not every element of an empty array passed.")
	testing.check(arrays.contains(arrays.of((1, "a")), (1, "a")), "The array does not contain its element.")
	testing.equal(arrays.count(xs, (x) { x == 2 }), 2)
}

arrays_are_joined = () {
	testing.equal(arrays.append(arrays.of(1), arrays.of(2, 3)), arrays.of(1, 2, 3))
	testing.equal(arrays.concat(arrays.of(arrays.of(1), arrays.of(), arrays.of(2, 3))), arrays.of(1, 2, 3))
	testing.equal(arrays.concat(arrays.of()), arrays.of())
}

// What is outside the array is left out, on both sides.
parts_are_taken = () {
	xs = arrays.of(1, 2, 3, 4)
	testing.equal(arrays.slice(xs, 1, 2), arrays.of(2, 3))
	testing.equal(arrays.slice(xs, 3, 5), arrays.of(4))
	testing.equal(arrays.slice(xs, 9, 1), arrays.of())
	testing.equal(arrays.slice(xs, -1, 3), arrays.of(1, 2))
	testing.equal(arrays.slice(xs, -5, 3), arrays.of())
	testing.equal(arrays.slice(xs, 1, -1), arrays.of())
	testing.equal(arrays.slice(xs, math.min_int, math.max_int), arrays.of())
	testing.equal(arrays.slice(xs, 1, math.max_int), arrays.of(2, 3, 4))
	testing.equal(arrays.slice(xs, math.min_int, math.min_int), arrays.of())
	testing.equal(arrays.take(xs, 1), arrays.of(1))
	testing.equal(arrays.take(xs, 9), xs)
	testing.equal(arrays.take(xs, -1), arrays.of())
	testing.equal(arrays.skip(xs, 1), arrays.of(2, 3, 4))
	testing.equal(arrays.skip(xs, 9), arrays.of())
	testing.equal(arrays.skip(xs, -1), xs)
}

parts_are_taken_by_a_condition = () {
	xs = arrays.of(1, 2, 3, 1)
	testing.equal(arrays.take_while(xs, (x) { x < 3 }), arrays.of(1, 2))
	testing.equal(arrays.skip_while(xs, (x) { x < 3 }), arrays.of(3, 1))
	testing.equal(arrays.take_while(xs, (x) { x < 9 }), xs)
	testing.equal(arrays.skip_while(xs, (x) { x < 9 }), arrays.of())
}

an_array_does_not_change = () {
	xs = arrays.of(3, 1, 2)
	testing.equal(arrays.set(xs, 1, 9), arrays.of(3, 9, 2))
	testing.equal(arrays.insert(xs, 1, 9), arrays.of(3, 9, 1, 2))
	testing.equal(arrays.insert(xs, 3, 9), arrays.of(3, 1, 2, 9))
	testing.equal(arrays.remove(xs, 0), arrays.of(1, 2))
	testing.equal(arrays.remove(arrays.of("a"), 0), arrays.of())
	testing.equal(arrays.reverse(xs), arrays.of(2, 1, 3))
	testing.equal(arrays.sort(xs), arrays.of(1, 2, 3))
	testing.equal(xs, arrays.of(3, 1, 2))
	testing.equal(testing.panics(() { arrays.set(xs, 3, 0) }), "arrays.set: the index 3 is out of range.")
	testing.equal(testing.panics(() { arrays.insert(xs, 4, 0) }), "arrays.insert: the index 4 is out of range.")
	testing.equal(testing.panics(() { arrays.insert(xs, -1, 0) }), "arrays.insert: the index -1 is out of range.")
	testing.equal(testing.panics(() { arrays.remove(xs, 3) }), "arrays.remove: the index 3 is out of range.")
}

elements_are_sorted = () {
	testing.equal(arrays.sort(arrays.of("b", "a", "B")), arrays.of("B", "a", "b"))
	testing.equal(arrays.sort(arrays.of(2.5, 1, 2, 1.0)), arrays.of(1, 1.0, 2, 2.5))
	testing.equal(arrays.sort_descending(arrays.of(math.min_int, 0, math.max_int)), arrays.of(math.max_int, 0, math.min_int))
	testing.equal(arrays.sort_descending(arrays.of(2, 3, 1)), arrays.of(3, 2, 1))
	// Equal elements keep their order.
	words = arrays.of("cc", "b", "aa", "a")
	testing.equal(arrays.sort_by(words, strings.length), arrays.of("b", "a", "cc", "aa"))
	testing.equal(arrays.sort_with(words, (_, _) { 0 }), words)
	testing.equal(arrays.distinct(arrays.of((1, "a"), (2, "b"), (1, "a"))), arrays.of((1, "a"), (2, "b")))
}

a_long_array_is_sorted = () {
	scattered = arrays.init(10000, (i) { i * 7919 % 10007 })
	sorted = arrays.sort(scattered)
	testing.check(in_order(sorted), "'sort' left the numbers out of order.")
	testing.equal(arrays.sum(sorted), arrays.sum(scattered))
	testing.equal(arrays.sort(sorted), sorted)
	testing.equal(arrays.sort_with(scattered, (a, b) { compare(b, a) }), arrays.sort_descending(scattered))
	// Shorter texts are in another order than the numbers.
	texts = arrays.map(scattered, show)
	testing.equal(arrays.sort(texts), arrays.sort_with(texts, (a, b) { compare(strings.codes(a), strings.codes(b)) }))
}

elements_are_grouped = () {
	xs = arrays.of(1, 2, 3, 4, 5)
	testing.equal(arrays.group_by(xs, (x) { x % 2 }), arrays.of((1, arrays.of(1, 3, 5)), (0, arrays.of(2, 4))))
	testing.equal(arrays.partition(xs, (x) { x > 3 }), (arrays.of(4, 5), arrays.of(1, 2, 3)))
}

arrays_are_paired = () {
	pairs = arrays.of((1, "a"), (2, "b"))
	testing.equal(arrays.zip(arrays.of(1, 2, 3), arrays.of("a", "b")), pairs)
	testing.equal(arrays.unzip(pairs), (arrays.of(1, 2), arrays.of("a", "b")))
}

consecutive_elements_are_grouped = () {
	xs = arrays.of(1, 2, 3)
	testing.equal(arrays.chunks(xs, 2), arrays.of(arrays.of(1, 2), arrays.of(3)))
	testing.equal(arrays.chunks(xs, math.max_int), arrays.of(xs))
	testing.equal(arrays.chunks(arrays.of(), 2), arrays.of())
	testing.equal(arrays.windows(xs, 2), arrays.of(arrays.of(1, 2), arrays.of(2, 3)))
	testing.equal(arrays.windows(xs, math.max_int), arrays.of())
	testing.equal(testing.panics(() { arrays.chunks(xs, 0) }), "arrays.chunks: the size must be positive.")
	testing.equal(testing.panics(() { arrays.windows(xs, 0) }), "arrays.windows: the size must be positive.")
}

numbers_are_added = () {
	testing.equal(arrays.sum(arrays.range(1, 11)), 55)
	testing.equal(arrays.sum(arrays.of()), 0)
	testing.equal(arrays.sum_float(arrays.of(1.5, 2.5)), 4.0)
}

a_sum_outside_the_range_of_int_stops_the_program = () {
	testing.equal(testing.panics(() { arrays.sum(arrays.of(math.max_int, 1)) }), "Integer overflow.")
}

extremes_are_found = () {
	xs = arrays.of(3, 9, 2)
	testing.equal(arrays.min(xs), #Some(2))
	testing.equal(arrays.max(xs), #Some(9))
	pairs = arrays.of((1, 5), (2, 3), (3, 5), (4, 3))
	testing.equal(arrays.max_by(pairs, (pair) { pair.1 }), #Some((1, 5)))
	testing.equal(arrays.min_by(pairs, (pair) { pair.1 }), #Some((2, 3)))
	none : Array[Int] = arrays.of()
	testing.equal(arrays.max(none), #None())
}

a_failure_in_a_function_is_raised = () {
	stopped = testing.raises(() {
		arrays.sort_with(arrays.of(2, 1, 3), (first, second) {
			@if(first == 3 || second == 3, raise("three"), compare(first, second))
		})
	})
	testing.equal(stopped, "three")
	texts = arrays.init(1000, (i) { show(i * 7919 % 1009) })
	late = testing.raises(() {
		arrays.sort_with(texts, (first, second) { @if(first == "500", raise(first), compare(first, second)) })
	})
	testing.equal(late, "500")
}

numbers = schemas.array(schemas.int |> schemas.minimum(-50) |> schemas.maximum(50))

// Whether no number is greater than the one after it.
in_order = (numbers : Array[Int]) -> Bool {
	arrays.all(arrays.windows(numbers, 2), (pair) { arrays.at(pair, 0) <= arrays.at(pair, 1) })
}

arrays_follow_their_laws = () {
	testing.property(numbers, (xs) {
		sorted = arrays.sort(xs)
		testing.check(in_order(sorted), "'sort' left " <> show(sorted) <> " out of order.")
		testing.equal(arrays.sort(arrays.reverse(xs)), sorted)
		testing.equal(arrays.reverse(sorted), arrays.sort_descending(xs))
		testing.equal(arrays.reverse(arrays.reverse(xs)), xs)
		testing.equal(arrays.concat(arrays.chunks(xs, 3)), xs)
		testing.equal(arrays.unzip(arrays.zip(xs, sorted)), (xs, sorted))
		at = random.int(-2, arrays.length(xs) + 3)
		testing.equal(arrays.append(arrays.take(xs, at), arrays.skip(xs, at)), xs)
		(even, odd) = arrays.partition(xs, (n) { n % 2 == 0 })
		testing.equal(arrays.sort(arrays.append(even, odd)), sorted)
		testing.equal(arrays.contains(xs, 7), arrays.exists(xs, (n) { n == 7 }))
	})
}

// Of elements that are equal in the order, the one that was first stays first.
sorting_keeps_the_order_of_equals = () {
	testing.property(schemas.array(schemas.int |> schemas.minimum(0) |> schemas.maximum(3)), (keys) {
		// Numbers and other keys are sorted in different ways.
		sorted = arrays.sort_by(arrays.indexed(keys), ((_, key)) { key })
		testing.equal(sorted, arrays.sort_by(sorted, ((index, key)) { (key, index) }))
		texts = arrays.sort_by(arrays.indexed(keys), ((_, key)) { show(key) })
		testing.equal(texts, sorted)
	})
}

the_greatest_by_a_key_is_found = () {
	words = arrays.of("a", "ccc", "bb", "ddd")
	testing.equal(arrays.max_by(words, strings.length), #Some("ccc"))
	testing.equal(arrays.min_by(words, strings.length), #Some("a"))
	testing.equal(arrays.max_by(arrays.of[String](), strings.length), #None())
}
