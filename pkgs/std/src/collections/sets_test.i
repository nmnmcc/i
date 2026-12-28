// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/sets,
	(not, show) = std/core,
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
	testing.check(sets.contains(low, 2), "2 is not in " <> show(low) <> ".")
	testing.check(not(sets.contains(low, 4)), "4 is in " <> show(low) <> ".")
	testing.equal(low, sets.from_array(arrays.of(1, 2, 3)))
	none : sets.#Set[Int] = sets.empty()
	testing.check(sets.is_empty(none), "'is_empty' does not hold for a set without elements.")
	testing.check(not(sets.is_empty(low)), "'is_empty' holds for " <> show(low) <> ".")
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
	testing.check(not(sets.is_subset(high, low)), show(high) <> " is a subset of " <> show(low) <> ".")
	part = sets.from_array(arrays.of(1, 3))
	testing.check(sets.is_subset(part, low), show(part) <> " is no subset of " <> show(low) <> ".")
	testing.check(sets.is_subset(sets.empty(), low), "The empty set is no subset of " <> show(low) <> ".")
}

elements_are_visited_in_order = () {
	testing.equal(sets.fold(low, "", (text, n) { text <> arrays.at(arrays.of("-", "a", "b", "c"), n) }), "abc")
	testing.equal(sets.to_array(sets.filter(low, (n) { n != 2 })), arrays.of(1, 3))
}

numbers = schemas.array(schemas.int |> schemas.minimum(0) |> schemas.maximum(20))

sets_follow_their_laws = () {
	testing.property(@schemas.of((numbers, numbers)), ((first_values, second_values)) {
		(first, second) = (sets.from_array(first_values), sets.from_array(second_values))
		testing.equal(sets.to_array(first), arrays.sort(arrays.distinct(first_values)))
		testing.equal(sets.union(first, second), sets.from_array(arrays.append(first_values, second_values)))
		testing.equal(sets.union(sets.difference(first, second), sets.intersection(first, second)), first)
		testing.equal(sets.is_subset(first, second), sets.is_empty(sets.difference(first, second)))
		testing.equal(sets.intersection(first, second), sets.intersection(second, first))
	})
}
