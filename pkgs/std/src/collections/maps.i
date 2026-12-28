// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Maps from keys to values. A map cannot change, so 'insert' returns a new map that shares most of the old one. Keys
// are ordered by 'compare', and every operation on one key takes time in proportion to the logarithm of the size. Two
// maps are equal when they have the same keys and values, however they were made.
//
//     ages = maps.of(ada = 36, alan = 41)
//     maps.get(maps.insert(ages, "grace", 46), "grace") // #Some(46)
//
// Functions that visit the pairs do so in the order of the keys.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	(compare, hash, if, show) = std/core,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(
	#Map,
	of,
	empty,
	is_empty,
	size,
	get,
	get_or,
	contains_key,
	insert,
	remove,
	update,
	from_array,
	to_array,
	keys,
	values,
	fold,
	map,
	filter,
	union,
	min,
	max,
)

// The map is a treap: a search tree whose nodes are also heap-ordered by the hashes of their keys. Its shape depends
// only on its keys, so '==' compares maps by their contents.

--- csharp pure
using System.Collections.Immutable;
using System.Linq;
using I.Runtime;

// The labels of a set in ordinal order, and their values. A set of i keeps the values after those of its positions.
public static string[] Labels(object set) => ((SetValue)set).Shape.Labels;

public static ImmutableArray<V> LabeledValues<V>(object set)
{
    var value = (SetValue)set;
    return [.. value.Fields.Skip(value.Shape.Positions).Cast<V>()];
}
--- i

// A #Map maps keys to values. Its constructor is not exported: only this module looks inside one.
#Map = [K, V](root = Tree[K, V])

#Leaf = ()
#Branch = [K, V](key = K & Data, value = V, priority = Int, size = Int, left = Tree[K, V], right = Tree[K, V])
Tree = [K, V] #Leaf | #Branch[K, V]

// of returns a map whose keys are the labels of the arguments, such as 'maps.of(ada = 36, alan = 41)'. The labels of a
// set become the keys of a map with 'maps.of(..set)'.
of = [V](.. = entries : V) -> #Map[String, V] {
	from_array(arrays.zip(labels(entries), labeled_values[V](entries)))
}

// empty returns a map without keys, as in 'ages : #Map[String, Int] = maps.empty()'.
empty = [K, V]() -> #Map[K, V] { #Map(root = #Leaf()) }

// is_empty reports whether the map has no keys.
is_empty = [K, V](map : #Map[K, V]) -> Bool { size(map) == 0 }

// size returns the number of keys.
size = [K, V](map : #Map[K, V]) -> Int { tree_size(map.root) }

// get returns the value of 'key', if the map has the key.
get = [K, V](map : #Map[K, V], key : K & Data) -> Option[V] { find(map.root, key) }

// get_or returns the value of 'key', or 'otherwise' if the map does not have the key.
get_or = [K, V](map : #Map[K, V], key : K & Data, otherwise : V) -> V {
	options.default_value(get(map, key), otherwise)
}

// contains_key reports whether the map has 'key'.
contains_key = [K, V](map : #Map[K, V], key : K & Data) -> Bool { options.is_some(get(map, key)) }

// insert returns the map with 'value' for 'key', in place of any value that the key had.
insert = [K, V](map : #Map[K, V], key : K & Data, value : V) -> #Map[K, V] {
	#Map(root = place(map.root, branch(key, value)))
}

// remove returns the map without 'key'. A map that does not have the key is returned as it is.
remove = [K, V](map : #Map[K, V], key : K & Data) -> #Map[K, V] {
	(less, _, more) = split(map.root, key)
	#Map(root = merge(less, more))
}

// update returns the map with what 'change' makes of the value of 'key'. 'change' receives '#None' when the map does
// not have the key, and returns '#None' to remove it.
update = [K, V, N](map : #Map[K, V], key : K & Data, change : (Option[V]) <- (..N) -> Option[V]) -> #Map[K, V] {
	change(get(map, key))
	|> (#Some(value)) { insert(map, key, value) }
	 & (#None()) { remove(map, key) }
}

// from_array returns a map of the pairs. A later pair replaces an earlier one with the same key.
from_array = [K, V](pairs : Array[(K & Data, V)]) -> #Map[K, V] {
	// Of equal keys the last is kept: the sort keeps their order.
	sorted = arrays.sort_by(pairs, ((key, _)) { key })
	count = arrays.length(sorted)
	kept = arrays.filter(arrays.indexed(sorted), ((index, (key, _))) {
		index == count - 1 || compare(key, arrays.at(sorted, index + 1).0) != 0
	})
	unique = arrays.map(kept, ((_, pair)) { pair })
	priorities = arrays.map(unique, ((key, _)) { hash(key) })
	#Map(root = build(unique, priorities, 0, arrays.length(unique)))
}

// to_array returns the pairs in the order of the keys.
to_array = [K, V](map : #Map[K, V]) -> Array[(K & Data, V)] {
	coroutines.collect((emit : ((K & Data, V)) -> ()) { walk(map.root, emit) })
}

// What 'show' writes for a map, such as 'maps.from_array(arrays.of(("a", 1), ("b", 2)))'.
to_source = [K, V](map : #Map[K, V]) -> String { "maps.from_array(" <> show(to_array(map)) <> ")" }

// keys returns the keys in order.
keys = [K, V](map : #Map[K, V]) -> Array[K & Data] {
	arrays.map(to_array(map), ((key, _)) { key })
}

// values returns the values in the order of their keys.
values = [K, V](map : #Map[K, V]) -> Array[V] {
	arrays.map(to_array(map), ((_, value)) { value })
}

// fold combines the pairs in the order of the keys.
fold = [K, V, S, N](map : #Map[K, V], state : S, step : (S, K & Data, V) <- (..N) -> S) -> S {
	arrays.fold(to_array(map), state, (combined, (key, value)) { step(combined, key, value) })
}

// map returns a map with the same keys, and the values that 'change' makes of the old ones. It calls 'change' in the
// order of the keys.
map = [K, V, B, N](map : #Map[K, V], change : (V) <- (..N) -> B) -> #Map[K, B] {
	#Map(root = map_tree(map.root, change))
}

// filter returns the pairs that satisfy 'keep'. It calls 'keep' in the order of the keys.
filter = [K, V, N](map : #Map[K, V], keep : (K & Data, V) <- (..N) -> Bool) -> #Map[K, V] {
	#Map(root = filter_tree(map.root, keep))
}

// union returns the keys of both maps. For a key in both, the value is that of 'second'.
union = [K, V](first : #Map[K, V], second : #Map[K, V]) -> #Map[K, V] {
	#Map(root = unite(first.root, second.root))
}

// min returns the pair with the least key, if there is one.
min = [K, V](map : #Map[K, V]) -> Option[(K & Data, V)] { leftmost(map.root) }

// max returns the pair with the greatest key, if there is one.
max = [K, V](map : #Map[K, V]) -> Option[(K & Data, V)] { rightmost(map.root) }

// ---- The tree ----

walk = [K, V](tree : Tree[K, V], action : ((K & Data, V)) -> ()) -> () {
	tree
	|> (#Leaf()) { () }
	 & (node : #Branch[K, V]) {
		walk(node.left, action)
		action((node.key, node.value))
		walk(node.right, action)
	 }
}

tree_size : [K, V](Tree[K, V]) -> Int = (#Leaf()) { 0 } & (#Branch(size, ..)) { size }

// The tree of the pairs from 'from' to before 'to', which are sorted by key and have distinct keys.
build = [K, V](pairs : Array[(K & Data, V)], priorities : Array[Int], from : Int, to : Int) -> Tree[K, V] {
	@if(from == to, #Leaf(), {
		top = highest(priorities, from + 1, to, from)
		(key, value) = arrays.at(pairs, top)
		#Branch(
			key      = key,
			value    = value,
			priority = arrays.at(priorities, top),
			size     = to - from,
			left     = build(pairs, priorities, from, top),
			right    = build(pairs, priorities, top + 1, to),
		)
	})
}

// The index of the highest priority from 'at' to before 'to', or 'best' if none is higher.
highest = (priorities : Array[Int], at : Int, to : Int, best : Int) -> Int {
	@if(at == to, best, {
		better = @if(arrays.at(priorities, at) > arrays.at(priorities, best), at, best)
		highest(priorities, at + 1, to, better)
	})
}

// A tree of one pair.
branch = [K, V](key : K & Data, value : V) -> #Branch[K, V] {
	#Branch(key = key, value = value, priority = hash(key), size = 1, left = #Leaf(), right = #Leaf())
}

// The node with other children.
join = [K, V](node : #Branch[K, V], left : Tree[K, V], right : Tree[K, V]) -> Tree[K, V] {
	#Branch(..node, size = tree_size(left) + tree_size(right) + 1, left = left, right = right)
}

// Whether the first node belongs above the second. Keys decide between equal priorities.
is_above = [K, V](first : #Branch[K, V], second : #Branch[K, V]) -> Bool {
	first.priority > second.priority || { first.priority == second.priority && compare(first.key, second.key) < 0 }
}

find = [K, V](tree : Tree[K, V], key : K & Data) -> Option[V] {
	tree
	|> (#Leaf()) { #None() }
	 & (node : #Branch[K, V]) {
		order = compare(key, node.key)
		@if(order == 0, #Some(node.value), find(@if(order < 0, node.left, node.right), key))
	 }
}

// The tree with 'added', which replaces the node with the same key. It goes where its priority puts it, and only the
// nodes that are then under it have to be split.
place = [K, V](tree : Tree[K, V], added : #Branch[K, V]) -> Tree[K, V] {
	tree
	|> (#Leaf()) { added }
	 & (node : #Branch[K, V]) {
		compare(added.key, node.key)
		|> (0) { join(added, node.left, node.right) }
		 & (_ ? is_above(added, node)) {
			(less, _, more) = split(tree, added.key)
			join(added, less, more)
		 }
		 & (order ? order < 0) { join(node, place(node.left, added), node.right) }
		 & (_) { join(node, node.left, place(node.right, added)) }
	 }
}

// The nodes with keys below 'key', the value of 'key', and the nodes with keys above it.
split = [K, V](tree : Tree[K, V], key : K & Data) -> (Tree[K, V], Option[V], Tree[K, V]) {
	tree
	|> (#Leaf()) { (#Leaf(), #None(), #Leaf()) }
	 & (node : #Branch[K, V]) {
		compare(key, node.key)
		|> (0) { (node.left, #Some(node.value), node.right) }
		 & (order ? order < 0) {
			(less, found, more) = split(node.left, key)
			(less, found, join(node, more, node.right))
		 }
		 & (_) {
			(less, found, more) = split(node.right, key)
			(join(node, node.left, less), found, more)
		 }
	 }
}

// Joins two trees, where every key of the first is below every key of the second.
merge : [K, V](Tree[K, V], Tree[K, V]) -> Tree[K, V] =
	  (#Leaf(), high) { high }
	& (low, #Leaf()) { low }
	& (low, high ? is_above(low, high)) { join(low, low.left, merge(low.right, high)) }
	& (low, high) { join(high, merge(low, high.left), high.right) }

// The keys of both trees. For a key in both, the value is that of the second.
unite : [K, V](Tree[K, V], Tree[K, V]) -> Tree[K, V] =
	  (#Leaf(), second) { second }
	& (first, #Leaf()) { first }
	& (first, second ? is_above(first, second)) {
		(less, found, more) = split(second, first.key)
		node = #Branch(..first, value = options.default_value(found, first.value))
		join(node, unite(first.left, less), unite(first.right, more))
	}
	& (first, second) {
		(less, _, more) = split(first, second.key)
		join(second, unite(less, second.left), unite(more, second.right))
	}

map_tree = [K, V, B, N](tree : Tree[K, V], change : (V) <- (..N) -> B) -> Tree[K, B] {
	tree
	|> (#Leaf()) { #Leaf() }
	 & (node : #Branch[K, V]) {
		left = map_tree(node.left, change)
		value = change(node.value)
		right = map_tree(node.right, change)
		#Branch(..node, value = value, left = left, right = right)
	 }
}

filter_tree = [K, V, N](tree : Tree[K, V], keep : (K & Data, V) <- (..N) -> Bool) -> Tree[K, V] {
	tree
	|> (#Leaf()) { #Leaf() }
	 & (node : #Branch[K, V]) {
		left = filter_tree(node.left, keep)
		is_kept = keep(node.key, node.value)
		right = filter_tree(node.right, keep)
		@if(is_kept, join(node, left, right), merge(left, right))
	 }
}

leftmost : [K, V](Tree[K, V]) -> Option[(K & Data, V)] =
	  (#Leaf()) { #None() }
	& (#Branch(left = #Leaf(), key, value, ..)) { #Some((key, value)) }
	& (node) { leftmost(node.left) }

rightmost : [K, V](Tree[K, V]) -> Option[(K & Data, V)] =
	  (#Leaf()) { #None() }
	& (#Branch(right = #Leaf(), key, value, ..)) { #Some((key, value)) }
	& (node) { rightmost(node.right) }
