// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	std/data/math,
	std/data/schemas,
	std/data/strings,
	(#None, #Some) = std/options,
	std/testing,
)

(
	lists_are_taken_apart,
	integers_are_listed,
	each_element_is_changed,
	elements_are_combined,
	elements_are_found,
	lists_are_joined,
	parts_are_taken,
	elements_are_sorted,
	a_long_list_takes_no_stack,
	lists_do_what_arrays_do,
	every_element_is_asked,
)

numbers = lists.from_array(arrays.of(5, 3, 8))

listed = (list : List[Any], expected : Array[Data]) { testing.equal(lists.to_array(list), expected) }

lists_are_taken_apart = () {
	testing.equal(numbers, #Cons(5, #Cons(3, #Cons(8, #Nil()))))
	testing.equal((lists.head(numbers), lists.head(#Nil())), (#Some(5), #None()))
	testing.equal((lists.tail(#Cons(1, #Nil())), lists.tail(#Nil())), (#Some(#Nil()), #None()))
	testing.equal((lists.get(numbers, 2), lists.get(numbers, 3), lists.get(numbers, -1)), (#Some(8), #None(), #None()))
	testing.equal((lists.length(numbers), lists.is_empty(numbers), lists.is_empty(#Nil())), (3, #False(), #True()))
}

integers_are_listed = () {
	listed(lists.range(1, 4), arrays.of(1, 2, 3))
	listed(lists.range(4, 1), arrays.of())
	listed(lists.range(math.min_int, math.min_int + 2), arrays.of(math.min_int, math.min_int + 1))
	listed(lists.range(0, math.min_int), arrays.of())
}

each_element_is_changed = () {
	listed(lists.map(numbers, (x) { x + 1 }), arrays.of(6, 4, 9))
	listed(lists.filter(numbers, (x) { x > 3 }), arrays.of(5, 8))
	listed(lists.choose(lists.from_array(arrays.of("1", "a", "3")), strings.parse_int), arrays.of(1, 3))
	listed(lists.flat_map(lists.range(0, 4), (n) { lists.range(0, n) }), arrays.of(0, 0, 1, 0, 1, 2))
}

elements_are_combined = () {
	words = lists.from_array(arrays.of("a", "b", "c"))
	testing.equal(lists.fold(words, "", (all, one) { all <> one }), "abc")
	testing.equal(lists.fold_back(words, "", (all, one) { all <> one }), "cba")
	testing.equal(lists.sum(numbers), 16)
}

elements_are_found = () {
	testing.equal(lists.find(numbers, (x) { x < 5 }), #Some(3))
	testing.equal(lists.find(numbers, (x) { x > 8 }), #None())
	testing.equal((lists.exists(numbers, (x) { x == 8 }), lists.all(numbers, (x) { x > 3 })), (#True(), #False()))
	testing.equal((lists.contains(numbers, 3), lists.contains(numbers, 4)), (#True(), #False()))
	testing.equal(lists.count(numbers, (x) { x > 3 }), 2)
}

lists_are_joined = () {
	listed(lists.append(lists.range(0, 2), lists.range(5, 7)), arrays.of(0, 1, 5, 6))
	listed(lists.concat(lists.from_array(arrays.of(lists.range(0, 1), #Nil(), lists.range(1, 3)))), arrays.of(0, 1, 2))
	listed(lists.reverse(numbers), arrays.of(8, 3, 5))
	listed(lists.zip(numbers, lists.from_array(arrays.of("a", "b"))), arrays.of((5, "a"), (3, "b")))
}

parts_are_taken = () {
	listed(lists.take(numbers, 2), arrays.of(5, 3))
	listed(lists.skip(numbers, 2), arrays.of(8))
	listed(lists.take(numbers, 9), arrays.of(5, 3, 8))
	listed(lists.skip(numbers, 9), arrays.of())
	listed(lists.take(numbers, -1), arrays.of())
	listed(lists.skip(numbers, -1), arrays.of(5, 3, 8))
	(large, small) = lists.partition(numbers, (x) { x > 4 })
	listed(large, arrays.of(5, 8))
	listed(small, arrays.of(3))
}

elements_are_sorted = () {
	listed(lists.sort(numbers), arrays.of(3, 5, 8))
	listed(lists.sort_by(numbers, (x) { 0 - x }), arrays.of(8, 5, 3))
	listed(lists.sort_with(numbers, (_, _) { 0 }), arrays.of(5, 3, 8))
}

a_long_list_takes_no_stack = () {
	long = lists.range(0, 200000)
	testing.equal(lists.sum(lists.map(long, (x) { x * 2 })), 39999800000)
	testing.equal(lists.length(lists.from_array(lists.to_array(long))), 200000)
	testing.equal(long, lists.range(0, 200000))
}

lists_do_what_arrays_do = () {
	testing.property(schemas.array(schemas.int |> schemas.minimum(-50) |> schemas.maximum(50)), (xs) {
		list = lists.from_array(xs)
		testing.equal(lists.to_array(list), xs)
		testing.equal(lists.to_array(lists.reverse(list)), arrays.reverse(xs))
		testing.equal(lists.to_array(lists.sort(list)), arrays.sort(xs))
		testing.equal((lists.length(list), lists.sum(list)), (arrays.length(xs), arrays.sum(xs)))
	})
}

every_element_is_asked = () {
	small = (n : Int) { n < 3 }
	testing.equal(
		(lists.all(#Nil(), small), lists.all(#Cons(1, #Cons(2, #Nil())), small), lists.all(#Cons(1, #Cons(3, #Nil())), small)),
		(#True(), #True(), #False()),
	)
}
