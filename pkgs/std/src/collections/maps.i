// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Maps from keys to values. A map cannot change, so 'insert' returns a new map that shares most of the old one. Keys
// are ordered by 'compare', and every operation on one key takes time in proportion to the logarithm of the size.
//
// The map is a treap: a search tree whose nodes are also heap-ordered by the hashes of their keys. Its shape depends
// only on its keys, so '==' compares maps by their contents.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	(compare, hash, show) = std/core,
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

#Leaf = ()
#Branch = [K, V](key = K & Data, value = V, priority = Int, size = Int, left = Tree[K, V], right = Tree[K, V])
Tree = [K, V] #Leaf | #Branch[K, V]
#Map = [K, V](root = Tree[K, V])

// A map whose keys are the labels of the arguments, such as 'maps.of(ada = 36, alan = 41)'. The labels of a set become the
// keys of a map with 'maps.of(..set)'.
of = [V](.. = entries : V) -> #Map[String, V] {
	from_array(arrays.zip(labels(entries), labeled_values[V](entries)))
}

// A map without keys, as in 'ages : #Map[String, Int] = maps.empty()'.
empty = [K, V]() -> #Map[K, V] { #Map(root = #Leaf()) }

is_empty = [K, V](map : #Map[K, V]) -> Bool { size(map) == 0 }

// The number of keys.
size = [K, V](map : #Map[K, V]) -> Int { tree_size(map.root) }

// The value of a key, if the map has the key.
get = [K, V](map : #Map[K, V], key : K & Data) -> Option[V] { find(map.root, key) }

// The value of a key, or the given value if the map does not have the key.
get_or = [K, V](map : #Map[K, V], key : K & Data, otherwise : V) -> V {
	get(map, key) |> (#Some(value)) { value } & (#None()) { otherwise }
}

contains_key = [K, V](map : #Map[K, V], key : K & Data) -> Bool {
	get(map, key) |> (#Some(_)) { #True() } & (#None()) { #False() }
}

// The map with the value for the key, instead of the value that it had.
insert = [K, V](map : #Map[K, V], key : K & Data, value : V) -> #Map[K, V] {
	#Map(root = place(map.root, single(key, value)))
}

// The map without the key.
remove = [K, V](map : #Map[K, V], key : K & Data) -> #Map[K, V] {
	(less, _, more) = split(map.root, key)
	#Map(root = merge(less, more))
}

// Replaces the value of a key with what 'change' makes of it. 'change' receives '#None' when the map does not have
// the key, and returns '#None' to remove the key.
update = [K, V, N](map : #Map[K, V], key : K & Data, change : (Option[V]) <- (..N) -> Option[V]) -> #Map[K, V] {
	change(get(map, key)) |> (#Some(value)) { insert(map, key, value) } & (#None()) { remove(map, key) }
}

// A map of the pairs. A later pair replaces an earlier one with the same key.
from_array = [K, V](pairs : Array[(K & Data, V)]) -> #Map[K, V] {
	// Of equal keys the last is kept: the sort keeps their order.
	sorted = arrays.sort_by(pairs, (pair : (K & Data, V)) -> Data { pair.0 })
	count = arrays.length(sorted)
	kept = arrays.filter(arrays.indexed(sorted), (entry : (Int, (K & Data, V))) -> Bool {
		entry.0 == count - 1 || compare(entry.1.0, arrays.at(sorted, entry.0 + 1).0) != 0
	})
	unique = arrays.map(kept, (entry : (Int, (K & Data, V))) -> (K & Data, V) { entry.1 })
	priorities = arrays.map(unique, (pair : (K & Data, V)) -> Int { hash(pair.0) })
	#Map(root = built(unique, priorities, 0, arrays.length(unique)))
}

// The pairs in the order of the keys.
to_array = [K, V](map : #Map[K, V]) -> Array[(K & Data, V)] {
	coroutines.collect((emit : ((K & Data, V)) -> ()) { walk(map.root, emit) })
}

// What 'show' writes for a map, such as 'maps.from_array(arrays.of(("a", 1), ("b", 2)))'.
to_source = [K, V](map : #Map[K, V]) -> String { "maps.from_array(" <> show(to_array(map)) <> ")" }

// The keys in order.
keys = [K, V](map : #Map[K, V]) -> Array[K & Data] {
	arrays.map(to_array(map), (pair : (K & Data, V)) -> { K & Data } { pair.0 })
}

// The values in the order of their keys.
values = [K, V](map : #Map[K, V]) -> Array[V] {
	arrays.map(to_array(map), (pair : (K & Data, V)) -> V { pair.1 })
}

// Combines the pairs in the order of the keys.
fold = [K, V, S, N](map : #Map[K, V], state : S, step : (S, K & Data, V) <- (..N) -> S) -> S {
	arrays.fold(to_array(map), state, (found : S, pair : (K & Data, V)) { step(found, pair.0, pair.1) })
}

// A map with the same keys, and the values that 'change' makes of the old ones.
map = [K, V, W, N](map : #Map[K, V], change : (V) <- (..N) -> W) -> #Map[K, W] {
	#Map(root = map_tree(map.root, change))
}

// The pairs that satisfy 'keep'.
filter = [K, V, N](map : #Map[K, V], keep : (K & Data, V) <- (..N) -> Bool) -> #Map[K, V] {
	#Map(root = filter_tree(map.root, keep))
}

// The keys of both maps. For a key in both, the value of the second map.
union = [K, V](first : #Map[K, V], second : #Map[K, V]) -> #Map[K, V] {
	#Map(root = unite(first.root, second.root))
}

// The pair with the least key.
min = [K, V](map : #Map[K, V]) -> Option[(K & Data, V)] { leftmost(map.root) }

// The pair with the greatest key.
max = [K, V](map : #Map[K, V]) -> Option[(K & Data, V)] { rightmost(map.root) }

// ---- the tree ----

walk = [K, V](tree : Tree[K, V], visit : ((K & Data, V)) -> ()) -> () {
	tree
	|> (#Leaf()) { () }
	 & (node : #Branch[K, V]) {
		walk(node.left, visit)
		visit((node.key, node.value))
		walk(node.right, visit)
	 }
}

tree_size : [K, V](Tree[K, V]) -> Int = (#Leaf()) { 0 } & (#Branch(size = n, ..)) { n }

// The tree of the pairs from 'from' to before 'to', which are sorted by key and have distinct keys.
built = [K, V](pairs : Array[(K & Data, V)], priorities : Array[Int], from : Int, to : Int) -> Tree[K, V] {
	from == to |> (#True()) { #Leaf() } & (#False()) {
		top = highest(priorities, from + 1, to, from)
		(key, value) = arrays.at(pairs, top)
		#Branch(
			key      = key,
			value    = value,
			priority = arrays.at(priorities, top),
			size     = to - from,
			left     = built(pairs, priorities, from, top),
			right    = built(pairs, priorities, top + 1, to),
		)
	}
}

// The index of the highest priority from 'at' to before 'to', or 'best' if none is higher.
highest = (priorities : Array[Int], at : Int, to : Int, best : Int) -> Int {
	at == to |> (#True()) { best } & (#False()) {
		higher = arrays.at(priorities, at) > arrays.at(priorities, best)
		highest(priorities, at + 1, to, higher |> (#True()) { at } & (#False()) { best })
	}
}

single = [K, V](key : K & Data, value : V) -> #Branch[K, V] {
	#Branch(key = key, value = value, priority = hash(key), size = 1, left = #Leaf(), right = #Leaf())
}

// The node with other children.
join = [K, V](node : #Branch[K, V], left : Tree[K, V], right : Tree[K, V]) -> Tree[K, V] {
	#Branch(
		key      = node.key,
		value    = node.value,
		priority = node.priority,
		size     = tree_size(left) + tree_size(right) + 1,
		left     = left,
		right    = right,
	)
}

// Whether the first node belongs above the second. Keys decide between equal priorities.
above = [K, V](first : #Branch[K, V], second : #Branch[K, V]) -> Bool {
	first.priority > second.priority || { first.priority == second.priority && compare(first.key, second.key) < 0 }
}

find = [K, V](tree : Tree[K, V], key : K & Data) -> Option[V] {
	tree
	|> (#Leaf()) { #None() }
	 & (#Branch(key = k, value = v, left = l, right = r, ..)) {
		order = compare(key, k)
		order == 0 |> (#True()) { #Some(v) } & (#False()) {
			order < 0 |> (#True()) { find(l, key) } & (#False()) { find(r, key) }
		}
	 }
}

// The tree with a node, which replaces the one with the same key. It goes where its priority puts it, and only the nodes
// that are then under it have to be split.
place = [K, V](tree : Tree[K, V], new : #Branch[K, V]) -> Tree[K, V] {
	tree
	|> (#Leaf()) { new }
	 & (node : #Branch[K, V]) {
		order = compare(new.key, node.key)
		order == 0 |> (#True()) { join(new, node.left, node.right) } & (#False()) {
			above(new, node)
			|> (#True()) {
				(less, _, more) = split(tree, new.key)
				join(new, less, more)
			}
			 & (#False()) {
				order < 0
				|> (#True()) { join(node, place(node.left, new), node.right) }
				 & (#False()) { join(node, node.left, place(node.right, new)) }
			 }
		}
	 }
}

// The nodes with keys below 'key', the value of 'key', and the nodes with keys above it.
split = [K, V](tree : Tree[K, V], key : K & Data) -> (Tree[K, V], Option[V], Tree[K, V]) {
	tree
	|> (#Leaf()) { (#Leaf(), #None(), #Leaf()) }
	 & (node : #Branch[K, V]) {
		order = compare(key, node.key)
		order == 0 |> (#True()) { (node.left, #Some(node.value), node.right) } & (#False()) {
			order < 0 |> (#True()) {
				(less, found, more) = split(node.left, key)
				(less, found, join(node, more, node.right))
			} & (#False()) {
				(less, found, more) = split(node.right, key)
				(join(node, node.left, less), found, more)
			}
		}
	 }
}

// Joins two trees, where every key of the first is below every key of the second.
merge = [K, V](low : Tree[K, V], high : Tree[K, V]) -> Tree[K, V] {
	(low, high)
	|> ((#Leaf(), t : Tree[K, V])) { t }
	 & ((t : #Branch[K, V], #Leaf())) { t }
	 & ((first : #Branch[K, V], second : #Branch[K, V])) {
		above(first, second)
		|> (#True()) { join(first, first.left, merge(first.right, second)) }
		 & (#False()) { join(second, merge(first, second.left), second.right) }
	 }
}

unite = [K, V](first : Tree[K, V], second : Tree[K, V]) -> Tree[K, V] {
	(first, second)
	|> ((#Leaf(), t : Tree[K, V])) { t }
	 & ((t : #Branch[K, V], #Leaf())) { t }
	 & ((first : #Branch[K, V], second : #Branch[K, V])) {
		above(first, second)
		|> (#True()) {
			(less, found, more) = split(second, first.key)
			value = found |> (#Some(other)) { other } & (#None()) { first.value }
			node : #Branch[K, V] = #Branch(key = first.key, value = value, priority = first.priority, size = 0, left = #Leaf(), right = #Leaf())
			join(node, unite(first.left, less), unite(first.right, more))
		}
		 & (#False()) {
			(less, _, more) = split(first, second.key)
			join(second, unite(less, second.left), unite(more, second.right))
		 }
	 }
}

map_tree = [K, V, W, N](tree : Tree[K, V], change : (V) <- (..N) -> W) -> Tree[K, W] {
	tree
	|> (#Leaf()) { #Leaf() }
	 & (node : #Branch[K, V]) {
		left = map_tree(node.left, change)
		value = change(node.value)
		right = map_tree(node.right, change)
		#Branch(key = node.key, value = value, priority = node.priority, size = node.size, left = left, right = right)
	 }
}

filter_tree = [K, V, N](tree : Tree[K, V], keep : (K & Data, V) <- (..N) -> Bool) -> Tree[K, V] {
	tree
	|> (#Leaf()) { #Leaf() }
	 & (node : #Branch[K, V]) {
		left = filter_tree(node.left, keep)
		kept = keep(node.key, node.value)
		right = filter_tree(node.right, keep)
		kept |> (#True()) { join(node, left, right) } & (#False()) { merge(left, right) }
	 }
}

leftmost = [K, V](tree : Tree[K, V]) -> Option[(K & Data, V)] {
	tree
	|> (#Leaf()) { #None() }
	 & (node : #Branch[K, V]) {
		node.left |> (#Leaf()) { #Some((node.key, node.value)) } & (rest : #Branch[K, V]) { leftmost(rest) }
	 }
}

rightmost = [K, V](tree : Tree[K, V]) -> Option[(K & Data, V)] {
	tree
	|> (#Leaf()) { #None() }
	 & (node : #Branch[K, V]) {
		node.right |> (#Leaf()) { #Some((node.key, node.value)) } & (rest : #Branch[K, V]) { rightmost(rest) }
	 }
}
