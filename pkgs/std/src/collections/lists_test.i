// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	(not, show) = std/core,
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
	all_holds_only_if_every_element_does,
)

numbers = lists.from_array(arrays.of(5, 3, 8))

// Fails the test unless the elements of 'list' are those of 'expected'.
equal_elements = (list : List[Any], expected : Array[Data]) { testing.equal(lists.to_array(list), expected) }

lists_are_taken_apart = () {
	testing.equal(numbers, #Cons(5, #Cons(3, #Cons(8, #Nil()))))
	testing.equal((lists.head(numbers), lists.head(#Nil())), (#Some(5), #None()))
	testing.equal((lists.tail(#Cons(1, #Nil())), lists.tail(#Nil())), (#Some(#Nil()), #None()))
	testing.equal((lists.get(numbers, 2), lists.get(numbers, 3), lists.get(numbers, -1)), (#Some(8), #None(), #None()))
	testing.equal(lists.length(numbers), 3)
	testing.check(not(lists.is_empty(numbers)), "'is_empty' holds for " <> show(numbers) <> ".")
	testing.check(lists.is_empty(#Nil()), "'is_empty' does not hold for an empty list.")
}

integers_are_listed = () {
	equal_elements(lists.range(1, 4), arrays.of(1, 2, 3))
	equal_elements(lists.range(4, 1), arrays.of())
	equal_elements(lists.range(math.min_int, math.min_int + 2), arrays.of(math.min_int, math.min_int + 1))
	equal_elements(lists.range(0, math.min_int), arrays.of())
}

each_element_is_changed = () {
	equal_elements(lists.map(numbers, (x) { x + 1 }), arrays.of(6, 4, 9))
	equal_elements(lists.filter(numbers, (x) { x > 3 }), arrays.of(5, 8))
	equal_elements(lists.choose(lists.from_array(arrays.of("1", "a", "3")), strings.parse_int), arrays.of(1, 3))
	equal_elements(lists.flat_map(lists.range(0, 4), (n) { lists.range(0, n) }), arrays.of(0, 0, 1, 0, 1, 2))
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
	testing.check(lists.exists(numbers, (x) { x == 8 }), "No element of " <> show(numbers) <> " is 8.")
	testing.check(not(lists.all(numbers, (x) { x > 3 })), "Every element of " <> show(numbers) <> " is greater than 3.")
	testing.check(lists.contains(numbers, 3), "3 is not found in " <> show(numbers) <> ".")
	testing.check(not(lists.contains(numbers, 4)), "4 is found in " <> show(numbers) <> ".")
	testing.equal(lists.count(numbers, (x) { x > 3 }), 2)
}

lists_are_joined = () {
	equal_elements(lists.append(lists.range(0, 2), lists.range(5, 7)), arrays.of(0, 1, 5, 6))
	equal_elements(lists.concat(lists.from_array(arrays.of(lists.range(0, 1), #Nil(), lists.range(1, 3)))), arrays.of(0, 1, 2))
	equal_elements(lists.reverse(numbers), arrays.of(8, 3, 5))
	equal_elements(lists.zip(numbers, lists.from_array(arrays.of("a", "b"))), arrays.of((5, "a"), (3, "b")))
}

parts_are_taken = () {
	equal_elements(lists.take(numbers, 2), arrays.of(5, 3))
	equal_elements(lists.skip(numbers, 2), arrays.of(8))
	equal_elements(lists.take(numbers, 9), arrays.of(5, 3, 8))
	equal_elements(lists.skip(numbers, 9), arrays.of())
	equal_elements(lists.take(numbers, -1), arrays.of())
	equal_elements(lists.skip(numbers, -1), arrays.of(5, 3, 8))
	(large, small) = lists.partition(numbers, (x) { x > 4 })
	equal_elements(large, arrays.of(5, 8))
	equal_elements(small, arrays.of(3))
}

elements_are_sorted = () {
	equal_elements(lists.sort(numbers), arrays.of(3, 5, 8))
	equal_elements(lists.sort_by(numbers, (x) { 0 - x }), arrays.of(8, 5, 3))
	equal_elements(lists.sort_with(numbers, (_, _) { 0 }), arrays.of(5, 3, 8))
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
		testing.equal(lists.length(list), arrays.length(xs))
		testing.equal(lists.sum(list), arrays.sum(xs))
	})
}

all_holds_only_if_every_element_does = () {
	small = (n : Int) { n < 3 }
	testing.check(lists.all(#Nil(), small), "Not every element of an empty list passed.")
	testing.check(lists.all(#Cons(1, #Cons(2, #Nil())), small), "Not every number below 3 passed.")
	testing.check(not(lists.all(#Cons(1, #Cons(3, #Nil())), small)), "A number that is not below 3 passed.")
}
