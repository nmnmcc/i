// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Sets of values. A set cannot change, so 'add' returns a new set. Two sets are equal when they have the same elements,
// and the elements of a set are in the order of 'compare'.
//
//     seen = sets.from_array(arrays.of("b", "a", "b"))
//     sets.to_array(seen) // arrays.of("a", "b")

(
	std/collections/arrays,
	std/collections/maps,
	(not, show) = std/core,
)

(
	#Set,
	empty,
	is_empty,
	size,
	contains,
	add,
	remove,
	from_array,
	to_array,
	fold,
	filter,
	union,
	intersection,
	difference,
	is_subset,
)

// A set is a map whose values are '()'.

// A #Set holds values, each of them once.
#Set = [A](items = maps.#Map[A, ()])

// empty returns a set without elements, as in 'seen : #Set[Int] = sets.empty()'.
empty = [A]() -> #Set[A] { #Set(items = maps.empty()) }

// is_empty reports whether the set has no elements.
is_empty = [A](set : #Set[A]) -> Bool { maps.is_empty(set.items) }

// size returns the number of elements.
size = [A](set : #Set[A]) -> Int { maps.size(set.items) }

// contains reports whether 'value' is in the set.
contains = [A](set : #Set[A], value : A & Data) -> Bool { maps.contains_key(set.items, value) }

// add returns the set with 'value' in it.
add = [A](set : #Set[A], value : A & Data) -> #Set[A] { #Set(items = maps.insert(set.items, value, ())) }

// remove returns the set without 'value'.
remove = [A](set : #Set[A], value : A & Data) -> #Set[A] { #Set(items = maps.remove(set.items, value)) }

// from_array returns the set of the values.
from_array = [A](values : Array[A & Data]) -> #Set[A] { arrays.fold(values, empty(), add) }

// to_array returns the elements in order.
to_array = [A](set : #Set[A]) -> Array[A & Data] { maps.keys(set.items) }

// What 'show' writes for a set, such as 'sets.from_array(arrays.of(1, 2))'.
to_source = [A](set : #Set[A]) -> String { "sets.from_array(" <> show(to_array(set)) <> ")" }

// fold combines the elements in order.
fold = [A, S, N](set : #Set[A], state : S, step : (S, A & Data) <- (..N) -> S) -> S {
	arrays.fold(to_array(set), state, step)
}

// filter returns the elements that satisfy 'keep'. It calls 'keep' in the order of the elements.
filter = [A, N](set : #Set[A], keep : (A & Data) <- (..N) -> Bool) -> #Set[A] {
	#Set(items = maps.filter(set.items, (key, _) { keep(key) }))
}

// union returns the elements of either set.
union = [A](first : #Set[A], second : #Set[A]) -> #Set[A] { #Set(items = maps.union(first.items, second.items)) }

// intersection returns the elements of both sets.
intersection = [A](first : #Set[A], second : #Set[A]) -> #Set[A] {
	filter(first, (value) { contains(second, value) })
}

// difference returns the elements of 'first' that are not in 'second'.
difference = [A](first : #Set[A], second : #Set[A]) -> #Set[A] {
	filter(first, (value) { not(contains(second, value)) })
}

// is_subset reports whether every element of 'first' is in 'second'.
is_subset = [A](first : #Set[A], second : #Set[A]) -> Bool {
	arrays.all(to_array(first), (value) { contains(second, value) })
}
