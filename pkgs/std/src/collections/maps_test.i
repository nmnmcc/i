// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	std/collections/sets,
	(compare, if, not, show) = std/core,
	std/data/schemas,
	(#None, #Some) = std/options,
	std/system/random,
	std/testing,
)

(
	keys_have_values,
	labels_become_keys,
	a_map_does_not_change,
	a_value_is_updated,
	pairs_are_in_the_order_of_the_keys,
	maps_are_equal_by_their_contents,
	maps_are_combined,
	the_least_and_the_greatest_key_are_found,
	every_order_of_changes_makes_the_same_map,
	an_older_map_keeps_its_keys,
	a_large_map_has_every_key,
	a_map_is_like_pairs,
	a_map_is_shown_as_its_source,
)

ages = maps.from_array(arrays.of(("bo", 7), ("al", 9), ("cy", 5)))

keys_have_values = () {
	testing.equal(maps.size(ages), 3)
	testing.equal((maps.get(ages, "al"), maps.get(ages, "zz")), (#Some(9), #None()))
	testing.equal((maps.get_or(ages, "al", 0), maps.get_or(ages, "zz", 0)), (9, 0))
	testing.check(maps.contains_key(ages, "bo"), "'bo' is not a key of " <> show(ages) <> ".")
	testing.check(not(maps.contains_key(ages, "zz")), "'zz' is a key of " <> show(ages) <> ".")
	none : maps.#Map[Int, Int] = maps.empty()
	testing.check(maps.is_empty(none), "'is_empty' does not hold for a map without keys.")
	testing.check(not(maps.is_empty(ages)), "'is_empty' holds for " <> show(ages) <> ".")
	testing.equal(maps.size(none), 0)
}

labels_become_keys = () {
	testing.equal(maps.of(bo = 7, al = 9, cy = 5), ages)
	testing.equal(maps.of(), maps.empty[String, Int]())
	book = (3, title = "Emma", born = 1775)
	(_, .. = rest) = book
	testing.equal(maps.to_array(maps.of(..rest, title = "Persuasion")), arrays.of(("born", 1775), ("title", "Persuasion")))
}

a_map_does_not_change = () {
	testing.equal(maps.get(maps.insert(ages, "al", 1), "al"), #Some(1))
	testing.equal(maps.size(maps.insert(ages, "al", 1)), 3)
	testing.equal(maps.keys(maps.remove(ages, "al")), arrays.of("bo", "cy"))
	testing.equal(maps.remove(ages, "zz"), ages)
	testing.equal(maps.get(ages, "al"), #Some(9))
}

a_value_is_updated = () {
	older = maps.update(ages, "al", (#Some(age)) { #Some(age + 1) } & (#None()) { #Some(0) })
	testing.equal(maps.get(older, "al"), #Some(10))
	testing.equal(maps.size(maps.update(ages, "di", (_) { #Some(1) })), 4)
	testing.equal(maps.get(maps.update(ages, "al", (_) { #None() }), "al"), #None())
}

pairs_are_in_the_order_of_the_keys = () {
	testing.equal(maps.to_array(ages), arrays.of(("al", 9), ("bo", 7), ("cy", 5)))
	testing.equal(maps.keys(ages), arrays.of("al", "bo", "cy"))
	testing.equal(maps.values(maps.map(ages, (age) { age * 2 })), arrays.of(18, 14, 10))
	testing.equal(maps.fold(ages, "", (names, name, _) { names <> name }), "albocy")
	testing.equal(maps.keys(maps.filter(ages, (_, age) { age > 5 })), arrays.of("al", "bo"))
}

maps_are_equal_by_their_contents = () {
	testing.equal(maps.from_array(arrays.of((1, 2), (3, 4))), maps.from_array(arrays.of((3, 4), (1, 0), (1, 2))))
	testing.not_equal(maps.from_array(arrays.of((1, 2))), maps.from_array(arrays.of((1, 3))))
}

maps_are_combined = () {
	both = maps.union(ages, maps.from_array(arrays.of(("al", 1), ("di", 2))))
	testing.equal(maps.to_array(both), arrays.of(("al", 1), ("bo", 7), ("cy", 5), ("di", 2)))
	testing.equal(maps.union(ages, maps.empty()), ages)
	testing.equal(maps.union(maps.empty(), ages), ages)
}

the_least_and_the_greatest_key_are_found = () {
	testing.equal(maps.min(ages), #Some(("al", 9)))
	testing.equal(maps.max(ages), #Some(("cy", 5)))
	none : maps.#Map[Int, Int] = maps.empty()
	testing.equal(maps.min(none), #None())
	testing.equal(maps.max(none), #None())
}

// Inserting and removing keys in any order leaves the map that has only the keys that are left.
every_order_of_changes_makes_the_same_map = () {
	expected = maps.from_array(arrays.init(50, (i) { (i * 2, i) }))
	testing.each(arrays.range(0, 20), (seed : Int) {
		keys = random.seeded(seed, () { random.shuffle(arrays.range(0, 100)) })
		full = arrays.fold(keys, maps.empty(), (map : maps.#Map[Int, Int], key) { maps.insert(map, key, key / 2) })
		testing.equal(maps.size(full), 100)
		even = arrays.fold(keys, full, (map, key) { @if(key % 2 == 0, map, maps.remove(map, key)) })
		testing.equal(even, expected)
		testing.equal(compare(even, expected), 0)
	})
}

// The older map shares most of its tree with the newer ones, which change in place only what is theirs alone.
an_older_map_keeps_its_keys = () {
	old = maps.from_array(arrays.init(3000, (i) { (i * 2, i) }))
	pairs = maps.to_array(old)
	more = arrays.fold(arrays.range(0, 3000), old, (map, i) { maps.insert(map, i * 2 + 1, i) })
	fewer = arrays.fold(arrays.range(0, 3000), old, (map, i) { @if(i % 3 == 0, map, maps.remove(map, i * 2)) })
	changed = maps.map(old, (value) { value + 1 })
	testing.equal(maps.to_array(old), pairs)
	testing.equal(maps.keys(more), arrays.range(0, 6000))
	testing.equal(maps.keys(fewer), arrays.init(1000, (i) { i * 6 }))
	testing.equal((maps.size(more), maps.size(fewer)), (6000, 1000))
	testing.equal(maps.get(changed, 10), #Some(6))
	testing.equal(arrays.fold(arrays.range(0, 3000), more, (map, i) { maps.remove(map, i * 2 + 1) }), old)
}

a_large_map_has_every_key = () {
	large = arrays.fold(arrays.range(0, 20000), maps.empty(), (map : maps.#Map[Int, Int], i) { maps.insert(map, i, i * i) })
	testing.equal(maps.size(large), 20000)
	testing.equal(maps.get(large, 19999), #Some(399960001))
	testing.equal(maps.size(maps.filter(large, (key, _) { key % 2 == 0 })), 10000)
}

pairs = schemas.array(@schemas.of((schemas.int |> schemas.minimum(0) |> schemas.maximum(20), schemas.int)))

// The pairs of an array, of which the last one with a key counts, say what a map has to do.
a_map_is_like_pairs = () {
	testing.property(pairs, (entries) {
		map = maps.from_array(entries)
		// 'from_array' builds the tree at once, and the same one.
		one_by_one = arrays.fold(entries, maps.empty(), (built : maps.#Map[Int, Int], (key, value)) {
			maps.insert(built, key, value)
		})
		testing.equal(map, one_by_one)
		last_value = (key : Int) {
			options.map(arrays.find(arrays.reverse(entries), ((other, _)) { other == key }), (pair) { pair.1 })
		}
		keys = arrays.range(0, 21)
		testing.equal(arrays.map(keys, (key) { maps.get(map, key) }), arrays.map(keys, last_value))
		testing.equal(maps.keys(map), sets.to_array(sets.from_array(arrays.map(entries, ((key, _)) { key }))))
		testing.equal(maps.size(map), arrays.length(maps.to_array(map)))
		key = random.int(0, 21)
		without = maps.remove(map, key)
		testing.equal(maps.get(without, key), #None())
		testing.check(not(maps.contains_key(without, key)), "The map still has " <> show(key) <> ".")
		testing.equal(maps.insert(without, key, 7), maps.insert(map, key, 7))
	})
}

a_map_is_shown_as_its_source = () {
	source = "maps.from_array(arrays.of((\"al\", 9), (\"bo\", 7), (\"cy\", 5)))"
	testing.equal(show(ages), source)
	testing.equal(show(maps.of(nested = ages)), "maps.from_array(arrays.of((\"nested\", " <> source <> ")))")
	testing.equal(show(sets.from_array(maps.keys(ages))), "sets.from_array(arrays.of(\"al\", \"bo\", \"cy\"))")
}
