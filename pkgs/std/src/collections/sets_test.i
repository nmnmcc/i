// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/sets,
	std/data/schemas,
	std/testing,
)

(
	elements_are_contained_once,
	a_set_does_not_change,
	sets_are_combined,
	elements_are_visited_in_order,
	sets_follow_their_laws,
)

low = sets.from_array(arrays.of(3, 1, 2, 3))
high = sets.from_array(arrays.of(3, 4))

elements_are_contained_once = () {
	testing.equal(sets.to_array(low), arrays.of(1, 2, 3))
	testing.equal(sets.size(low), 3)
	testing.equal((sets.contains(low, 2), sets.contains(low, 4)), (#True(), #False()))
	testing.equal(low, sets.from_array(arrays.of(1, 2, 3)))
	none : sets.#Set[Int] = sets.empty()
	testing.equal((sets.is_empty(none), sets.is_empty(low)), (#True(), #False()))
}

a_set_does_not_change = () {
	testing.equal(sets.to_array(sets.add(low, 0)), arrays.of(0, 1, 2, 3))
	testing.equal(sets.to_array(sets.remove(low, 1)), arrays.of(2, 3))
	testing.equal(sets.remove(low, 9), low)
	testing.equal(sets.size(low), 3)
}

sets_are_combined = () {
	testing.equal(sets.to_array(sets.union(low, high)), arrays.of(1, 2, 3, 4))
	testing.equal(sets.to_array(sets.intersection(low, high)), arrays.of(3))
	testing.equal(sets.to_array(sets.difference(low, high)), arrays.of(1, 2))
	testing.equal(sets.is_subset(high, low), #False())
	testing.equal(sets.is_subset(sets.from_array(arrays.of(1, 3)), low), #True())
	testing.equal(sets.is_subset(sets.empty(), low), #True())
}

elements_are_visited_in_order = () {
	testing.equal(sets.fold(low, "", (text, n) { text <> arrays.at(arrays.of("-", "a", "b", "c"), n) }), "abc")
	testing.equal(sets.to_array(sets.filter(low, (n) { n != 2 })), arrays.of(1, 3))
}

numbers = schemas.array(schemas.int |> schemas.minimum(0) |> schemas.maximum(20))

sets_follow_their_laws = () {
	testing.property(@schemas.of((numbers, numbers)), ((first, second)) {
		(a, b) = (sets.from_array(first), sets.from_array(second))
		testing.equal(sets.to_array(a), arrays.sort(arrays.distinct(first)))
		testing.equal(sets.union(a, b), sets.from_array(arrays.append(first, second)))
		testing.equal(sets.union(sets.difference(a, b), sets.intersection(a, b)), a)
		testing.equal(sets.is_subset(a, b), sets.is_empty(sets.difference(a, b)))
		testing.equal(sets.intersection(a, b), sets.intersection(b, a))
	})
}
