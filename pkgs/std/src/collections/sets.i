// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Sets of values. A set cannot change, so 'add' returns a new set. It is a map whose values are '()', so '=='
// compares sets by their elements.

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

#Set = [A](items = maps.#Map[A, ()])

// A set without elements, as in 'seen : #Set[Int] = sets.empty()'.
empty = [A]() -> #Set[A] { #Set(items = maps.empty()) }

is_empty = [A](set : #Set[A]) -> Bool { maps.is_empty(set.items) }

size = [A](set : #Set[A]) -> Int { maps.size(set.items) }

contains = [A](set : #Set[A], value : A & Data) -> Bool { maps.contains_key(set.items, value) }

add = [A](set : #Set[A], value : A & Data) -> #Set[A] { #Set(items = maps.insert(set.items, value, ())) }

remove = [A](set : #Set[A], value : A & Data) -> #Set[A] { #Set(items = maps.remove(set.items, value)) }

from_array = [A](values : Array[A & Data]) -> #Set[A] {
	arrays.fold(values, empty(), (set : #Set[A], value : A & Data) -> #Set[A] { add(set, value) })
}

// The elements in order.
to_array = [A](set : #Set[A]) -> Array[A & Data] { maps.keys(set.items) }

// What 'show' writes for a set, such as 'sets.from_array(arrays.of(1, 2))'.
to_source = [A](set : #Set[A]) -> String { "sets.from_array(" <> show(to_array(set)) <> ")" }

// Combines the elements in order.
fold = [A, S, N](set : #Set[A], state : S, step : (S, A & Data) <- (..N) -> S) -> S {
	arrays.fold(to_array(set), state, step)
}

// The elements that satisfy 'keep'.
filter = [A, N](set : #Set[A], keep : (A & Data) <- (..N) -> Bool) -> #Set[A] {
	#Set(items = maps.filter(set.items, (key : A & Data, _ : ()) { keep(key) }))
}

// The elements of either set.
union = [A](first : #Set[A], second : #Set[A]) -> #Set[A] { #Set(items = maps.union(first.items, second.items)) }

// The elements of both sets.
intersection = [A](first : #Set[A], second : #Set[A]) -> #Set[A] {
	filter(first, (value : A & Data) -> Bool { contains(second, value) })
}

// The elements of the first set that are not in the second.
difference = [A](first : #Set[A], second : #Set[A]) -> #Set[A] {
	filter(first, (value : A & Data) -> Bool { not(contains(second, value)) })
}

// Whether every element of the first set is in the second.
is_subset = [A](first : #Set[A], second : #Set[A]) -> Bool {
	arrays.all(to_array(first), (value : A & Data) -> Bool { contains(second, value) })
}
