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
	(compare, hash, if, show) = std/core,
	(#None, #Some, Option) = std/options,
	(array_push, bit_and, shift_right) = std/primitives/values,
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

// The map is a search tree with several keys in each node. The hash of a key says on which level it is: one in 32 keys is
// above the lowest level, one in 1,024 above the next, and so on. So the shape of the tree depends only on its keys, '=='
// compares maps by their contents, and no operation has to balance anything. A node with n keys has n + 1 children, and
// one on the lowest level has none. The level of a child is below that of its parent, but not always by one.

labels : (Any) -> Array[String] = @extern("i_p_set_labels", pure = #True())
labeled_values : [V](Any) -> Array[V] = @extern("i_p_set_values", pure = #True())

// A #Map maps keys to values. Its constructor is not exported: only this module looks inside one.
#Map = [K, V](root = Tree[K, V])

#Leaf = ()
#Node = [K, V](level = Int, size = Int, keys = Array[K & Data], values = Array[V], children = Array[Tree[K, V]])
Tree = [K, V] #Leaf | #Node[K, V]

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
	#Map(root = place(map.root, key, value, level_of(hash(key))))
}

// remove returns the map without 'key'. A map that does not have the key is returned as it is.
remove = [K, V](map : #Map[K, V], key : K & Data) -> #Map[K, V] {
	#Map(root = delete(map.root, key))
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
	arrays.fold(pairs, empty[K, V](), (map, (key, value)) { insert(map, key, value) })
}

// to_array returns the pairs in the order of the keys.
to_array = [K, V](map : #Map[K, V]) -> Array[(K & Data, V)] {
	fold(map, arrays.of(), (pairs : Array[(K & Data, V)], key, value) { array_push(pairs, (key, value)) })
}

// What 'show' writes for a map, such as 'maps.from_array(arrays.of(("a", 1), ("b", 2)))'.
to_source = [K, V](map : #Map[K, V]) -> String { "maps.from_array(" <> show(to_array(map)) <> ")" }

// keys returns the keys in order.
keys = [K, V](map : #Map[K, V]) -> Array[K & Data] {
	fold(map, arrays.of(), (found : Array[K & Data], key, _) { array_push(found, key) })
}

// values returns the values in the order of their keys.
values = [K, V](map : #Map[K, V]) -> Array[V] {
	fold(map, arrays.of(), (found : Array[V], _, value) { array_push(found, value) })
}

// fold combines the pairs in the order of the keys.
fold = [K, V, S, N](map : #Map[K, V], state : S, step : (S, K & Data, V) <- (..N) -> S) -> S {
	visit(map.root, state, step)
}

// map returns a map with the same keys, and the values that 'change' makes of the old ones. It calls 'change' in the
// order of the keys.
map = [K, V, B, N](map : #Map[K, V], change : (V) <- (..N) -> B) -> #Map[K, B] {
	#Map(root = map_tree(map.root, change))
}

// filter returns the pairs that satisfy 'keep'. It calls 'keep' in the order of the keys.
filter = [K, V, N](map : #Map[K, V], keep : (K & Data, V) <- (..N) -> Bool) -> #Map[K, V] {
	fold(map, empty[K, V](), (kept, key, value) { @if(keep(key, value), insert(kept, key, value), kept) })
}

// union returns the keys of both maps. For a key in both, the value is that of 'second'.
union = [K, V](first : #Map[K, V], second : #Map[K, V]) -> #Map[K, V] {
	@if(size(first) > size(second), fold(second, first, insert), {
		fold(first, second, (both, key, value) { @if(contains_key(both, key), both, insert(both, key, value)) })
	})
}

// min returns the pair with the least key, if there is one.
min = [K, V](map : #Map[K, V]) -> Option[(K & Data, V)] { leftmost(map.root) }

// max returns the pair with the greatest key, if there is one.
max = [K, V](map : #Map[K, V]) -> Option[(K & Data, V)] { rightmost(map.root) }

// ---- The tree ----

// The level of a key with this hash: how often it can be divided by 32.
level_of = (hash : Int) -> Int { @if(bit_and(hash, 31) != 0 || hash == 0, 0, 1 + level_of(shift_right(hash, 5))) }

tree_size : [K, V](Tree[K, V]) -> Int = (#Leaf()) { 0 } & (#Node(size, ..)) { size }

// The index of 'key' among these keys, or if it is not there, -1 minus the index where it belongs.
position = [K](keys : Array[K & Data], key : K & Data, from : Int, to : Int) -> Int {
	@if(from == to, -1 - from, {
		middle = { from + to } / 2
		order = compare(key, arrays.at(keys, middle))
		@if(order == 0, middle, @if(order < 0, position(keys, key, from, middle), position(keys, key, middle + 1, to)))
	})
}

// The index of 'key' in a node.
locate = [K, V](node : #Node[K, V], key : K & Data) -> Int { position(node.keys, key, 0, arrays.length(node.keys)) }

find = [K, V](tree : Tree[K, V], key : K & Data) -> Option[V] {
	tree
	|> (#Leaf()) { #None() }
	 & (node : #Node[K, V]) {
		at = locate(node, key)
		@if(at >= 0, #Some(arrays.at(node.values, at)), {
			@if(node.level == 0, #None(), find(arrays.at(node.children, -1 - at), key))
		})
	 }
}

// A node with these parts. Without keys there is no node, but its only child.
node_of = [K, V](level : Int, keys : Array[K & Data], values : Array[V], children : Array[Tree[K, V]]) -> Tree[K, V] {
	@if(arrays.is_empty(keys), @if(level == 0, #Leaf(), arrays.at(children, 0)), {
		size = arrays.fold(children, arrays.length(keys), (sum, child) { sum + tree_size(child) })
		#Node(level = level, size = size, keys = keys, values = values, children = children)
	})
}

// The tree with 'value' for 'key', which belongs on the level 'level'. A node gives up a child before the child changes, so
// that what nothing else has changes in place.
place = [K, V](tree : Tree[K, V], key : K & Data, value : V, level : Int) -> Tree[K, V] {
	tree
	|> (#Leaf()) { single(key, value, level, tree, tree) }
	 & (#Node(level = highest, ..) ? highest < level) {
		(less, more) = split(tree, key)
		single(key, value, level, less, more)
	 }
	 & (node : #Node[K, V]) {
		found = locate(node, key)
		at = -1 - found
		@if(found >= 0, #Node(..node, keys = arrays.set(node.keys, found, key), values = arrays.set(node.values, found, value)), {
			@if(node.level == level, {
				children = @if(level == 0, node.children, {
					(less, more) = split(arrays.at(node.children, at), key)
					arrays.insert(arrays.set(node.children, at, more), at, less)
				})
				#Node(
					level    = level,
					size     = node.size + 1,
					keys     = arrays.insert(node.keys, at, key),
					values   = arrays.insert(node.values, at, value),
					children = children,
				)
			}, {
				child = arrays.at(node.children, at)
				before = node.size - tree_size(child)
				others = arrays.set(node.children, at, #Leaf())
				placed = place(child, key, value, level)
				#Node(..node, size = before + tree_size(placed), children = arrays.set(others, at, placed))
			})
		})
	 }
}

// A tree of one key above two others.
single = [K, V](key : K & Data, value : V, level : Int, less : Tree[K, V], more : Tree[K, V]) -> Tree[K, V] {
	node_of(level, arrays.of(key), arrays.of(value), @if(level == 0, arrays.of(), arrays.of(less, more)))
}

// The trees with the keys below and above 'key', which the tree does not have.
split = [K, V](tree : Tree[K, V], key : K & Data) -> (Tree[K, V], Tree[K, V]) {
	tree
	|> (#Leaf()) { (#Leaf(), #Leaf()) }
	 & (#Node(level, keys, values, children, ..)) {
		at = -1 - position(keys, key, 0, arrays.length(keys))
		(low, high) = @if(level == 0, (arrays.of(), arrays.of()), {
			(less, more) = split(arrays.at(children, at), key)
			(array_push(arrays.take(children, at), less), arrays.append(arrays.of(more), arrays.skip(children, at + 1)))
		})
		(
			node_of(level, arrays.take(keys, at), arrays.take(values, at), low),
			node_of(level, arrays.skip(keys, at), arrays.skip(values, at), high),
		)
	 }
}

// The tree without 'key'.
delete = [K, V](tree : Tree[K, V], key : K & Data) -> Tree[K, V] {
	tree
	|> (#Leaf()) { tree }
	 & (node : #Node[K, V]) {
		found = locate(node, key)
		@if(found < 0 && node.level == 0, tree, {
			at = @if(found >= 0, found, -1 - found)
			children = @if(node.level == 0, node.children, {
				child = arrays.at(node.children, at)
				@if(found >= 0, {
					joined = merge(child, arrays.at(node.children, at + 1))
					arrays.set(arrays.remove(node.children, at), at, joined)
				}, {
					others = arrays.set(node.children, at, #Leaf())
					arrays.set(others, at, delete(child, key))
				})
			})
			@if(found >= 0, {
				node_of(node.level, arrays.remove(node.keys, at), arrays.remove(node.values, at), children)
			}, node_of(node.level, node.keys, node.values, children))
		})
	 }
}

// Joins two trees, where every key of the first is below every key of the second.
merge : [K, V](Tree[K, V], Tree[K, V]) -> Tree[K, V] =
	  (#Leaf(), high) { high }
	& (low, #Leaf()) { low }
	& (low, high) {
		last = arrays.length(low.keys)
		@if(low.level > high.level, {
			children = arrays.set(low.children, last, merge(arrays.at(low.children, last), high))
			node_of(low.level, low.keys, low.values, children)
		}, @if(low.level < high.level, {
			children = arrays.set(high.children, 0, merge(low, arrays.at(high.children, 0)))
			node_of(high.level, high.keys, high.values, children)
		}, {
			children = @if(low.level == 0, arrays.of(), {
				middle = merge(arrays.at(low.children, last), arrays.at(high.children, 0))
				arrays.concat(arrays.of(arrays.take(low.children, last), arrays.of(middle), arrays.skip(high.children, 1)))
			})
			node_of(low.level, arrays.append(low.keys, high.keys), arrays.append(low.values, high.values), children)
		}))
	}

// visit combines the pairs in the order of the keys.
visit = [K, V, S, N](tree : Tree[K, V], state : S, step : (S, K & Data, V) <- (..N) -> S) -> S {
	tree |> (#Leaf()) { state } & (node : #Node[K, V]) { visit_from(node, state, step, 0) }
}

visit_from = [K, V, S, N](node : #Node[K, V], state : S, step : (S, K & Data, V) <- (..N) -> S, index : Int) -> S {
	now = @if(node.level == 0, state, visit(arrays.at(node.children, index), state, step))
	@if(index == arrays.length(node.keys), now, {
		visit_from(node, step(now, arrays.at(node.keys, index), arrays.at(node.values, index)), step, index + 1)
	})
}

map_tree = [K, V, B, N](tree : Tree[K, V], change : (V) <- (..N) -> B) -> Tree[K, B] {
	tree
	|> (#Leaf()) { #Leaf() }
	 & (#Node(level = 0, size, keys, values, ..)) {
		#Node(level = 0, size = size, keys = keys, values = arrays.map(values, change), children = arrays.of())
	 }
	 & (node : #Node[K, V]) { map_from(node, change, arrays.of(), arrays.of(map_tree(arrays.at(node.children, 0), change))) }
}

// Goes on with the first value that has no result yet, and the child after it.
map_from = [K, V, B, N](
	node     : #Node[K, V],
	change   : (V) <- (..N) -> B,
	values   : Array[B],
	children : Array[Tree[K, B]],
) -> Tree[K, B] {
	index = arrays.length(values)
	@if(index == arrays.length(node.values), {
		#Node(level = node.level, size = node.size, keys = node.keys, values = values, children = children)
	}, {
		changed = array_push(values, change(arrays.at(node.values, index)))
		map_from(node, change, changed, array_push(children, map_tree(arrays.at(node.children, index + 1), change)))
	})
}

leftmost : [K, V](Tree[K, V]) -> Option[(K & Data, V)] =
	  (#Leaf()) { #None() }
	& (node) {
		before = @if(node.level == 0, #None(), leftmost(arrays.at(node.children, 0)))
		options.or_else(before, #Some((arrays.at(node.keys, 0), arrays.at(node.values, 0))))
	}

rightmost : [K, V](Tree[K, V]) -> Option[(K & Data, V)] =
	  (#Leaf()) { #None() }
	& (node) {
		last = arrays.length(node.keys) - 1
		after = @if(node.level == 0, #None(), rightmost(arrays.at(node.children, last + 1)))
		options.or_else(after, #Some((arrays.at(node.keys, last), arrays.at(node.values, last))))
	}
