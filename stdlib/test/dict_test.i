(
	testlib = (test) = i/test
	i/core
	i/fail
	dict = i/dict
	int = i/int
	list = i/list
	set = i/set
	string = i/string
	option = (Some, None) = i/option
)

test("from_list_size_test", () {
	assert({ [(4, 0), (1, 0)] |> dict.from_list |> dict.size } == 2)
	()
})

test("from_list_duplicate_key_test", () {
	assert(dict.from_list([(1, 0), (1, 1)]) == dict.from_list([(1, 1)]))
	()
})

test("from_list_inequality_value_test", () {
	assert(dict.from_list([(1, 0), (2, 1)]) != dict.from_list([(1, 0), (2, 2)]))
	()
})

test("from_list_inequality_key_test", () {
	assert(dict.from_list([(1, 0), (2, 1)]) != dict.from_list([(1, 0), (3, 1)]))
	()
})

test("contains_key_empty_test", () {
	assert(
		core.not([] |> dict.from_list |> dict.contains(1)),
	)
	()
})

test("contains_key_present_test", () {
	assert([(1, 0)] |> dict.from_list |> dict.contains(1))
	()
})

test("contains_key_present_multiple_test", () {
	assert([(4, 0), (1, 0)] |> dict.from_list |> dict.contains(1))
	()
})

test("contains_key_absent_test", () {
	assert(
		core.not([(4, 0), (1, 0)] |> dict.from_list |> dict.contains(0)),
	)
	()
})

// Every container's `contains` takes the container first and gives `True`
// when the second argument is in it: a list element, a set member, a
// substring, or a dict key.
test("contains_all_containers_test", () {
	assert(list.contains([1, 2, 3], 2))
	assert(
		core.not(list.contains([1, 2, 3], 4)),
	)
	assert(
		set.contains(set.new() |> set.insert(2), 2),
	)
	assert(
		core.not(
			set.contains(set.new() |> set.insert(2), 4),
		),
	)
	assert(string.contains("theory", "ory"))
	assert(
		core.not(string.contains("theory", "xyz")),
	)
	assert(
		dict.contains(dict.from_list([("a", 1)]), "a"),
	)
	assert(
		core.not(
			dict.contains(dict.from_list([("a", 1)]), "b"),
		),
	)
})

test("new_size_test", () {
	assert(
		dict.size(dict.new()) == 0,
	)
	()
})

test("new_to_list_test", () {
	assert(
		dict.to_list(dict.new()) == [],
	)
	()
})

A = ()
B = ()
C = ()
Key = A | B | C

test("get_int_key_first_test", () {
	proplist = [(4, 0), (1, 1)]
	m = dict.from_list(proplist)

	assert(dict.get(m, 4) == Some(0))
	()
})

test("get_int_key_second_test", () {
	proplist = [(4, 0), (1, 1)]
	m = dict.from_list(proplist)

	assert(dict.get(m, 1) == Some(1))
	()
})

test("get_int_key_missing_test", () {
	proplist = [(4, 0), (1, 1)]
	m = dict.from_list(proplist)

	assert(dict.get(m, 2) == None())
	()
})

test("get_custom_key_a_test", () {
	proplist = [(A(), 0), (B(), 1)]
	m = dict.from_list(proplist)

	assert(dict.get(m, A()) == Some(0))
	()
})

test("get_custom_key_b_test", () {
	proplist = [(A(), 0), (B(), 1)]
	m = dict.from_list(proplist)

	assert(dict.get(m, B()) == Some(1))
	()
})

test("get_custom_key_missing_test", () {
	proplist = [(A(), 0), (B(), 1)]
	m = dict.from_list(proplist)

	assert(dict.get(m, C()) == None())
	()
})

test("get_bit_array_key_first_test", () {
	proplist = [(<<1, 2, 3>>, 0), (<<3, 2, 1>>, 1)]
	m = dict.from_list(proplist)

	assert(dict.get(m, <<1, 2, 3>>) == Some(0))
	()
})

test("get_bit_array_key_second_test", () {
	proplist = [(<<1, 2, 3>>, 0), (<<3, 2, 1>>, 1)]
	m = dict.from_list(proplist)

	assert(dict.get(m, <<3, 2, 1>>) == Some(1))
	()
})

test("get_bit_array_key_missing_test", () {
	proplist = [(<<1, 2, 3>>, 0), (<<3, 2, 1>>, 1)]
	m = dict.from_list(proplist)

	assert(dict.get(m, <<1, 3, 2>>) == None())
	()
})

test("insert_test", () {
	assert(
		{
			dict.new()
				|> dict.insert("a", 0)
				|> dict.insert("b", 1)
				|> dict.insert("c", 2)
		} ==
			dict.from_list([("a", 0), ("b", 1), ("c", 2)]),
	)
	()
})

test("map_values_test", () {
	assert(
		{
			[(1, 0), (2, 1), (3, 2)]
				|> dict.from_list
				|> dict.map_values((k, v) { k + v })
		} ==
			dict.from_list([(1, 1), (2, 3), (3, 5)]),
	)
	()
})

test("keys_test", () {
	assert(
		{
			[("a", 0), ("b", 1), ("c", 2)]
				|> dict.from_list
				|> dict.keys
				|> list.sort(string.compare)
		} ==
			["a", "b", "c"],
	)
	()
})

test("values_test", () {
	assert(
		{
			[("a", 0), ("b", 1), ("c", 2)]
				|> dict.from_list
				|> dict.values
				|> list.sort(int.compare)
		} ==
			[0, 1, 2],
	)
	()
})

test("take_test", () {
	assert(
		{
			[("a", 0), ("b", 1), ("c", 2)]
				|> dict.from_list
				|> dict.take(["a", "b", "d"])
		} ==
			dict.from_list([("a", 0), ("b", 1)]),
	)
	()
})

test("drop_test", () {
	assert(
		{
			[("a", 0), ("b", 1), ("c", 2)]
				|> dict.from_list
				|> dict.drop(["a", "b", "d"])
		} ==
			dict.from_list([("c", 2)]),
	)
	()
})

test("merge_same_key_first_wins_test", () {
	a = dict.from_list([("a", 2)])
	b = dict.from_list([("a", 0)])

	assert(dict.merge(a, b) == dict.from_list([("a", 0)]))
	()
})

test("merge_same_key_second_wins_test", () {
	a = dict.from_list([("a", 2)])
	b = dict.from_list([("a", 0)])

	assert(dict.merge(b, a) == dict.from_list([("a", 2)]))
	()
})

test("merge_first_test", () {
	a = dict.from_list([("a", 2), ("c", 4), ("d", 3)])
	b = dict.from_list([("a", 0), ("b", 1), ("c", 2)])

	assert(
		dict.merge(a, b) ==
			dict.from_list([("a", 0), ("b", 1), ("c", 2), ("d", 3)]),
	)
	()
})

test("merge_second_test", () {
	a = dict.from_list([("a", 2), ("c", 4), ("d", 3)])
	b = dict.from_list([("a", 0), ("b", 1), ("c", 2)])

	assert(
		dict.merge(b, a) ==
			dict.from_list([("a", 2), ("b", 1), ("c", 4), ("d", 3)]),
	)
	()
})

test("delete_test", () {
	assert(
		{
			[("a", 0), ("b", 1), ("c", 2)]
				|> dict.from_list
				|> dict.delete("a")
				|> dict.delete("d")
		} ==
			dict.from_list([("b", 1), ("c", 2)]),
	)
	()
})

test("update_existing_test", () {
	d = dict.from_list([("a", 0), ("b", 1), ("c", 2)])

	inc_or_zero = (x) { x |> (Some(i)) { i + 1 } & (None()) { 0 } }

	assert(
		dict.update(d, "a", inc_or_zero) ==
			dict.from_list([("a", 1), ("b", 1), ("c", 2)]),
	)
	()
})

test("update_existing_b_test", () {
	d = dict.from_list([("a", 0), ("b", 1), ("c", 2)])

	inc_or_zero = (x) { x |> (Some(i)) { i + 1 } & (None()) { 0 } }

	assert(
		dict.update(d, "b", inc_or_zero) ==
			dict.from_list([("a", 0), ("b", 2), ("c", 2)]),
	)
	()
})

test("update_new_test", () {
	d = dict.from_list([("a", 0), ("b", 1), ("c", 2)])

	inc_or_zero = (x) { x |> (Some(i)) { i + 1 } & (None()) { 0 } }

	assert(
		dict.update(d, "z", inc_or_zero) ==
			dict.from_list([("a", 0), ("b", 1), ("c", 2), ("z", 0)]),
	)
	()
})

test("fold_sum_test", () {
	d = dict.from_list([("a", 0), ("b", 1), ("c", 2), ("d", 3)])

	add = (acc, _, v) { v + acc }

	assert(dict.fold(d, 0, add) == 6)
	()
})

test("fold_keys_test", () {
	d = dict.from_list([("a", 0), ("b", 1), ("c", 2), ("d", 3)])

	prepend = (acc, k, _) { [k, ..acc] }

	assert(
		{ d |> dict.fold([], prepend) |> list.sort(string.compare) } ==
			["a", "b", "c", "d"],
	)
	()
})

test("fold_empty_test", () {
	add = (acc, _, v) { v + acc }

	assert(
		dict.fold(dict.from_list([]), 0, add) == 0,
	)
	()
})

test("each_test", () {
	d = dict.from_list([("a", 1), ("b", 2), ("c", 3), ("d", 4)])

	assert(
		dict.each(d, (k, v) {
			True() = (k, v) |>
				(("a", 1) | ("b", 2) | ("c", 3) | ("d", 4)) { True() }
				& (_) { False() }
			()
		}) ==
			(),
	)
	()
})

range = (start, end, a) {
	end - start |>
		(n ? n < 1) { a }
		& (_) { range(start, end - 1, [end - 1, ..a]) }
}

list_to_map = (xs) { xs |> list.map((n) { (n, n) }) |> dict.from_list }

grow_and_shrink_map = (initial_size, final_size) {
	range(0, initial_size, [])
		|> list_to_map |> (m) {
		list.fold(range(final_size, initial_size, []), m, (map, item) {
			dict.delete(map, item)
		})
	}
}

// maps should be equal even if the insert/removal order was different
test("insert_order_equality_small_test", () {
	assert(grow_and_shrink_map(8, 2) == grow_and_shrink_map(4, 2))
	()
})

test("insert_order_equality_medium_test", () {
	assert(grow_and_shrink_map(17, 10) == grow_and_shrink_map(12, 10))
	()
})

test("insert_order_equality_large_test", () {
	assert(grow_and_shrink_map(2000, 1000) == grow_and_shrink_map(1000, 1000))
	()
})

// ensure operations on a map don't mutate it
test("persistence_test", () {
	a = list_to_map([0])
	_ = dict.insert(a, 0, 5)
	_ = dict.insert(a, 1, 6)
	_ = dict.delete(a, 0)
	assert(dict.get(a, 0) == Some(0))
	()
})

// using maps as keys should work (tests hash function)
test("map_as_key_test", () {
	l = range(0, 1000, [])
	a = list_to_map(l)
	a2 = list_to_map(list.reverse(l))
	a3 = grow_and_shrink_map(2000, 1000)
	b = grow_and_shrink_map(60, 50)
	c = grow_and_shrink_map(50, 20)
	d = grow_and_shrink_map(2, 2)

	map1 = dict.new()
		|> dict.insert(a, "a")
		|> dict.insert(b, "b")
		|> dict.insert(c, "c")
		|> dict.insert(d, "d")

	assert(dict.get(map1, a) == Some("a"))
	assert(dict.get(map1, a2) == Some("a"))
	assert(dict.get(map1, a3) == Some("a"))
	assert(dict.get(map1, b) == Some("b"))
	assert(dict.get(map1, c) == Some("c"))
	assert(dict.get(map1, d) == Some("d"))
	assert(
		dict.get(dict.insert(map1, a2, "a2"), a) == Some("a2"),
	)
	assert(
		dict.get(dict.insert(map1, a3, "a3"), a) == Some("a3"),
	)
	()
})

test("large_n_get_test", () {
	n = 10_000
	l = range(0, n, [])

	m = list_to_map(l)
	list.map(l, (i) { assert(dict.get(m, i) == Some(i)) })
	()
})

test("large_n_after_shrink_test", () {
	n = 10_000
	l = range(0, n, [])

	m = grow_and_shrink_map(n, 0)
	list.map(l, (i) { assert(dict.get(m, i) == None()) })
	()
})

test("size_basic_test", () {
	n = 1000
	m = list_to_map(range(0, n, []))
	assert(dict.size(m) == n)
	()
})

test("size_after_shrink_test", () {
	n = 1000
	m = grow_and_shrink_map(n, n / 2)
	assert(dict.size(m) == n / 2)
	()
})

test("size_empty_after_delete_test", () {
	n = 1000
	m = grow_and_shrink_map(n, 0) |> dict.delete(0)
	assert(dict.size(m) == 0)
	()
})

test("size_insert_existing_test", () {
	m = list_to_map(range(0, 18, []))

	assert(
		dict.size(dict.insert(m, 1, 99)) == 18,
	)
	()
})

test("size_insert_existing_2_test", () {
	m = list_to_map(range(0, 18, []))

	assert(
		dict.size(dict.insert(m, 2, 99)) == 18,
	)
	()
})

test("is_empty_new_test", () {
	assert(
		dict.is_empty(dict.new()),
	)
	()
})

test("is_empty_with_element_test", () {
	assert(
		core.not(dict.new() |> dict.insert(1, 10) |> dict.is_empty()),
	)
	()
})

test("is_empty_after_delete_test", () {
	assert(
		dict.new() |> dict.insert(1, 10) |> dict.delete(1) |> dict.is_empty(),
	)
	()
})

// https://github.com/gleam-lang/stdlib/issues/435
test("peters_bug_test", () {
	assert(
		{
			dict.new()
				|> dict.insert(22, ())
				|> dict.insert(21, ())
				|> dict.insert(23, ())
				|> dict.insert(18, ())
				|> dict.insert(17, ())
				|> dict.insert(19, ())
				|> dict.insert(14, ())
				|> dict.insert(13, ())
				|> dict.insert(15, ())
				|> dict.insert(10, ())
				|> dict.insert(9, ())
				|> dict.insert(11, ())
				|> dict.insert(6, ())
				|> dict.insert(5, ())
				|> dict.insert(7, ())
				|> dict.insert(2, ())
				|> dict.insert(1, ())
				|> dict.insert(3, ())
				|> dict.get(0)
		} ==
			None(),
	)
	()
})

test("zero_must_be_contained_get_test", () {
	map = dict.new() |> dict.insert(0, ())

	assert(dict.get(map, 0) == Some(()))
	()
})

test("zero_must_be_contained_contains_key_test", () {
	map = dict.new() |> dict.insert(0, ())

	assert(dict.contains(map, 0) == True())
	()
})

test("empty_map_equality_first_test", () {
	map1 = dict.new()
	map2 = dict.from_list([(1, 2)])

	assert(map1 != map2)
	()
})

test("empty_map_equality_second_test", () {
	map1 = dict.new()
	map2 = dict.from_list([(1, 2)])

	assert(map2 != map1)
	()
})

test("extra_keys_equality_first_test", () {
	map1 = dict.from_list([(1, 2), (3, 4)])
	map2 = dict.from_list([(1, 2), (3, 4), (4, 5)])

	assert(map1 != map2)
	()
})

test("extra_keys_equality_second_test", () {
	map1 = dict.from_list([(1, 2), (3, 4)])
	map2 = dict.from_list([(1, 2), (3, 4), (4, 5)])

	assert(map2 != map1)
	()
})

test("combine_test", () {
	map1 = dict.from_list([("a", 3), ("b", 2)])
	map2 = dict.from_list([("a", 2), ("c", 3), ("d", 4)])

	assert(
		dict.combine(map1, map2, (one, other) { one - other }) ==
			dict.from_list([("a", 1), ("b", 2), ("c", 3), ("d", 4)]),
	)
	()
})

test("combine_with_empty_first_test", () {
	map1 = dict.from_list([("a", 3), ("b", 2)])

	assert(
		dict.combine(map1, dict.new(), (one, _) { one }) == map1,
	)
	()
})

test("combine_with_empty_second_test", () {
	map1 = dict.from_list([("a", 3), ("b", 2)])

	assert(
		dict.combine(dict.new(), map1, (one, _) { one }) == map1,
	)
	()
})

test("combine_with_no_overlapping_keys_test", () {
	map1 = dict.from_list([("a", 1), ("b", 2)])
	map2 = dict.from_list([("c", 3), ("d", 4)])

	assert(
		dict.combine(map1, map2, (one, _) { one }) ==
			dict.from_list([("a", 1), ("b", 2), ("c", 3), ("d", 4)]),
	)
	()
})

CollidingKey1 = ()
CollidingKey2 = ()
// Enums without fields all hash to 0 due to how the hash function works -
// we use this fact here to produce and test collisions.
//
// Object.keys() returns [] for variants without fields, so the hash always
// stays on it's initial value.
CollidingKey = CollidingKey1 | CollidingKey2

test("hash_collision_size_test", () {
	d = dict.new()
		|> dict.insert(CollidingKey1(), 1)
		|> dict.insert(CollidingKey2(), 2)

	assert(dict.size(d) == 2)
	()
})

test("hash_collision_get_first_test", () {
	d = dict.new()
		|> dict.insert(CollidingKey1(), 1)
		|> dict.insert(CollidingKey2(), 2)

	assert(dict.get(d, CollidingKey1()) == Some(1))
	()
})

test("hash_collision_get_second_test", () {
	d = dict.new()
		|> dict.insert(CollidingKey1(), 1)
		|> dict.insert(CollidingKey2(), 2)

	assert(dict.get(d, CollidingKey2()) == Some(2))
	()
})

test("hash_collision_equality_insert_order_test", () {
	d1 = dict.from_list([(CollidingKey1(), 1), (CollidingKey2(), 2)])
	d2 = dict.from_list([(CollidingKey2(), 2), (CollidingKey1(), 1)])

	assert(d1 == d2)
	()
})

test("hash_collision_map_as_key_test", () {
	d1 = dict.from_list([(CollidingKey1(), 1), (CollidingKey2(), 2)])
	d2 = dict.from_list([(CollidingKey2(), 2), (CollidingKey1(), 1)])
	d3 = dict.from_list([(CollidingKey1(), -20), (CollidingKey2(), 15)])

	outer = dict.new() |> dict.insert(d1, "inner") |> dict.insert(d3, "other")

	assert(dict.get(outer, d2) == Some("inner"))
	()
})

test("hash_collision_after_delete_size_test", () {
	d = dict.new()
		|> dict.insert(CollidingKey1(), 1)
		|> dict.insert(CollidingKey2(), 2)
	d = dict.delete(d, CollidingKey1())

	assert(dict.size(d) == 1)
	()
})

test("hash_collision_after_delete_get_first_test", () {
	d = dict.new()
		|> dict.insert(CollidingKey1(), 1)
		|> dict.insert(CollidingKey2(), 2)
	d = dict.delete(d, CollidingKey1())

	assert(dict.get(d, CollidingKey1()) == None())
	()
})

test("hash_collision_after_delete_get_second_test", () {
	d = dict.new()
		|> dict.insert(CollidingKey1(), 1)
		|> dict.insert(CollidingKey2(), 2)
	d = dict.delete(d, CollidingKey1())

	assert(dict.get(d, CollidingKey2()) == Some(2))
	()
})

Red = ()
Green = ()
Blue = ()
Colour = Red | Green | Blue

test("hash_collision_fold_green_test", () {
	colours = dict.from_list(
		[(Red(), "red"), (Green(), "green"), (Blue(), "blue")],
	)

	str = dict.fold(colours, "", (acc, _color, name) { acc <> name <> "\n" })
	assert(string.contains(str, "green\n"))
	()
})

test("hash_collision_fold_red_test", () {
	colours = dict.from_list(
		[(Red(), "red"), (Green(), "green"), (Blue(), "blue")],
	)

	str = dict.fold(colours, "", (acc, _color, name) { acc <> name <> "\n" })
	assert(string.contains(str, "red\n"))
	()
})

test("hash_collision_fold_blue_test", () {
	colours = dict.from_list(
		[(Red(), "red"), (Green(), "green"), (Blue(), "blue")],
	)

	str = dict.fold(colours, "", (acc, _color, name) { acc <> name <> "\n" })
	assert(string.contains(str, "blue\n"))
	()
})

test("hash_collision_map_size_test", () {
	colours = dict.from_list(
		[(Red(), "red"), (Green(), "green"), (Blue(), "blue")],
	)

	uppercase = dict.map_values(colours, (_colour, name) {
		string.to_upper(name)
	})

	assert(dict.size(uppercase) == 3)
	()
})

test("hash_collision_map_red_test", () {
	colours = dict.from_list(
		[(Red(), "red"), (Green(), "green"), (Blue(), "blue")],
	)

	uppercase = dict.map_values(colours, (_colour, name) {
		string.to_upper(name)
	})

	assert(dict.get(uppercase, Red()) == Some("RED"))
	()
})

test("hash_collision_map_green_test", () {
	colours = dict.from_list(
		[(Red(), "red"), (Green(), "green"), (Blue(), "blue")],
	)

	uppercase = dict.map_values(colours, (_colour, name) {
		string.to_upper(name)
	})

	assert(dict.get(uppercase, Green()) == Some("GREEN"))
	()
})

test("hash_collision_map_blue_test", () {
	colours = dict.from_list(
		[(Red(), "red"), (Green(), "green"), (Blue(), "blue")],
	)

	uppercase = dict.map_values(colours, (_colour, name) {
		string.to_upper(name)
	})

	assert(dict.get(uppercase, Blue()) == Some("BLUE"))
	()
})

test("hash_collision_values_test", () {
	colours = dict.from_list(
		[(Red(), "red"), (Green(), "green"), (Blue(), "blue")],
	)

	assert(
		list.sort(dict.values(colours), string.compare) ==
			["blue", "green", "red"],
	)
	()
})

test("hash_collision_keys_test", () {
	colours = dict.from_list(
		[(Red(), "red"), (Green(), "green"), (Blue(), "blue")],
	)

	assert(
		{
			dict.keys(colours)
				|> list.filter_map((k) { dict.get(colours, k) })
				|> list.sort(string.compare)
		} ==
			["blue", "green", "red"],
	)
	()
})

// Random operations, checked against a list of pairs as a model. The
// numbers come from a fixed generator, so every run is the same.
test_random_operations = (
	initial_seed : Int,
	num_ops : Int,
	key_space : Int,
	initial : dict.Dict(Int, Int)
) -> () {
	test_random_operations_loop(
		initial_seed,
		prng(initial_seed),
		num_ops,
		key_space,
		dict.to_list(initial),
		initial,
	)
}

test_random_operations_loop = (
	initial_seed : Int,
	seed : Int,
	remaining : Int,
	key_space : Int,
	proplist : List((Int, Int)),
	d : dict.Dict(Int, Int)
) -> () {
	{ remaining > 0 } |>
		(False()) { assert_dict_matches_proplist(d, proplist, initial_seed) }
		& (True()) {
			seed1 = prng(seed)
			op_choice = seed1 % 2
			seed2 = prng(seed1)
			key = seed2 % key_space
			op_choice |>
				// Insert
				(0) {
					test_random_operations_loop(
						initial_seed,
						seed2,
						remaining - 1,
						key_space,
						list.key_set(proplist, key, key * 2),
						dict.insert(d, key, key * 2),
					)
				}
				// Delete
				& (_) {
					new_proplist = list.key_pop(proplist, key) |>
						(Some((_, rest))) { rest }
						& (None()) { proplist }
					test_random_operations_loop(
						initial_seed,
						seed2,
						remaining - 1,
						key_space,
						new_proplist,
						dict.delete(d, key),
					)
				}
		}
}

run_many_random_tests = (
	count : Int,
	ops_per_test : Int,
	key_space : Int,
	initial : dict.Dict(Int, Int)
) -> () {
	go = (n, seed) {
		n |>
			(0) { () }
			& (_) {
				test_random_operations(seed, ops_per_test, key_space, initial)
				go(n - 1, prng(seed + n))
			}
	}
	go(count, 12345)
}

test("random_operations_small_test", () {
	run_many_random_tests(100, 50, 32, dict.new())
})

test("random_operations_medium_test", () {
	run_many_random_tests(100, 50, 200, range_dict(50))
})

test("random_operations_large_test", () {
	run_many_random_tests(3, 300, 600, range_dict(300))
})

range_dict = (size) {
	int.range(size, 0, [], (acc, x) { [x, ..acc] })
		|> list.map((x) { (x, x) })
		|> dict.from_list
}

prng = (state : Int) -> Int { { state * 48_271 } % 0x7FFFFFFF }

assert_dict_matches_proplist = <K, V>(
	d : dict.Dict(K, V),
	proplist : List((K, V)),
	seed : Int
) -> () {
	{ dict.size(d) == list.length(proplist) } |>
		(True()) { () }
		& (False()) {
			panic(
				"Size mismatch with seed " <>
					int.to_string(seed) <>
					": dict.size=" <>
					int.to_string(dict.size(d)) <>
					" proplist.size=" <>
					int.to_string(list.length(proplist)),
			)
		}
	list.each(proplist, (pair) {
		(key, value) = pair
		got = dict.get(d, key)
		{ got == Some(value) } |>
			(True()) { () }
			& (False()) {
				panic(
					"Get mismatch with seed " <>
						int.to_string(seed) <>
						": key=" <>
						string.inspect(key) <>
						", value=" <>
						string.inspect(value) <>
						", dict.get=" <>
						string.inspect(got),
				)
			}
	})
	{ d == dict.from_list(proplist) } |>
		(True()) { () }
		& (False()) {
			panic(
				"Structural equality failed with seed " <> int.to_string(seed),
			)
		}
}

// Tests for the hash trie, and for functions that are new in std.
test("get_option_test", () {
	d = dict.from_list([("a", 1), ("b", 2)])
	assert(dict.get(d, "a") == Some(1))
	assert(dict.get(d, "z") == None())
	assert(
		dict.get(dict.new(), 1) == None(),
	)
})

test("insert_replace_test", () {
	d = dict.new() |> dict.insert(1, "a") |> dict.insert(1, "b")
	assert(dict.size(d) == 1)
	assert(dict.get(d, 1) == Some("b"))
})

test("delete_missing_test", () {
	d = dict.from_list([(1, 1)])
	assert(dict.delete(d, 2) == d)
	assert(
		dict.size(dict.delete(d, 2)) == 1,
	)
	assert(dict.delete(d, 1) == dict.new())
	assert(
		dict.is_empty(dict.delete(d, 1)),
	)
})

test("equality_any_order_test", () {
	xs = list.range(1, 2000)
	a = dict.from_list(list.map(xs, (i) { (i, i * 2) }))
	b = dict.from_list(
		list.map(list.reverse(xs), (i) { (i, i * 2) }),
	)
	assert(a == b)
	// Deleting gives the same tree as never inserting.
	c = list.fold(list.range(2001, 3000), b, (d, i) { dict.insert(d, i, 0) })
	c2 = list.fold(list.range(2001, 3000), c, (d, i) { dict.delete(d, i) })
	assert(c2 == a)
})

test("many_keys_test", () {
	n = 100_000
	d = list.fold(list.range(1, n), dict.new(), (d, i) {
		dict.insert(d, i, i * i)
	})
	assert(dict.size(d) == n)
	assert(dict.get(d, 1) == Some(1))
	assert(dict.get(d, n) == Some(n * n))
	assert(dict.get(d, n + 1) == None())
	assert(
		list.all(list.range(1, n), (i) { dict.get(d, i) == Some(i * i) }),
	)
	d2 = list.fold(list.range(1, n), d, (d, i) {
		i % 2 |> (0) { dict.delete(d, i) } & (_) { d }
	})
	assert(dict.size(d2) == n / 2)
	assert(dict.get(d2, 2) == None())
	assert(dict.get(d2, 3) == Some(9))
	assert(
		list.sort(dict.keys(d2), int.compare) ==
			list.filter(list.range(1, n), int.is_odd),
	)
})

test("string_keys_test", () {
	keys = list.map(list.range(1, 5000), (i) { "key" <> int.to_string(i) })
	d = dict.from_list(list.map(keys, (k) { (k, string.length(k)) }))
	assert(dict.size(d) == 5000)
	assert(dict.get(d, "key4999") == Some(7))
	assert(dict.contains(d, "key1"))
	assert(
		core.not(dict.contains(d, "key0")),
	)
})

Point = (x = Int, y = Int)

test("any_key_type_test", () {
	d = dict.new()
		|> dict.insert(Point(x = 1, y = 2), "a")
		|> dict.insert((1, [2, 3]), "b")
		|> dict.insert(<<1, 2>>, "c")
		|> dict.insert(1.5, "d")
	assert(dict.size(d) == 4)
	assert(dict.get(d, Point(x = 1, y = 2)) == Some("a"))
	assert(dict.get(d, (1, [2, 3])) == Some("b"))
	assert(dict.get(d, <<1, 2>>) == Some("c"))
	assert(dict.get(d, 1.5) == Some("d"))
	assert(dict.get(d, Point(x = 2, y = 1)) == None())
})

test("zero_keys_test", () {
	// 0.0 and -0.0 are the same value, so they are one key.
	d = dict.new() |> dict.insert(0.0, "a") |> dict.insert(-.0.0, "b")
	assert(dict.size(d) == 1)
	assert(dict.get(d, 0.0) == Some("b"))
})

test("update_count_test", () {
	count = (words) {
		list.fold(words, dict.new(), (d, w) {
			dict.update(d, w, (x) { x |> (Some(n)) { n + 1 } & (None()) { 1 } })
		})
	}
	d = count(["a", "b", "a", "c", "a"])
	assert(dict.get(d, "a") == Some(3))
	assert(dict.get(d, "c") == Some(1))
	assert(
		{
			dict.update(d, "a", (n) {
				n |> (Some(i)) { i * 10 } & (None()) { 0 }
			})
				|> dict.get("a")
		} ==
			Some(30),
	)
})

test("update_missing_key_test", () {
	d = dict.from_list([("a", 1)])
	assert(
		dict.update(d, "z", (x) {
			x |> (Some(n)) { n + 1 } & (None()) { 7 }
		}) ==
			dict.from_list([("a", 1), ("z", 7)]),
	)
})

test("merge_combine_test", () {
	a = dict.from_list([(1, "a"), (2, "b")])
	b = dict.from_list([(2, "x"), (3, "y")])
	assert(dict.merge(a, b) == dict.from_list([(1, "a"), (2, "x"), (3, "y")]))
	assert(
		dict.combine(a, b, (x, y) { x <> y }) ==
			dict.from_list([(1, "a"), (2, "bx"), (3, "y")]),
	)
})

test("group_dict_test", () {
	g = dict.group(["apple", "avocado", "banana", "cherry", "blueberry"], (s) {
		string.slice(s, 0, 1)
	})
	assert(dict.get(g, "a") == Some(["apple", "avocado"]))
	assert(dict.get(g, "b") == Some(["banana", "blueberry"]))
	assert(dict.get(g, "c") == Some(["cherry"]))
})

test("fold_effects_test", () {
	d = dict.from_list([(1, 1), (2, 2)])
	r = fail.catch(() { dict.fold(d, 0, (_, _, _) { fail.raise("stop") }) })
	assert(r == Error("stop"))
})

test("map_values_keys_test", () {
	d = dict.from_list([(1, 10), (2, 20)])
	assert(
		dict.map_values(d, (k, v) { k + v }) ==
			dict.from_list([(1, 11), (2, 22)]),
	)
	assert(
		dict.map_values(dict.new(), (k, v) { k + v }) == dict.new(),
	)
})

test("filter_take_drop_test", () {
	d = dict.from_list(
		list.map(list.range(1, 10), (i) { (i, i) }),
	)
	assert(
		dict.size(dict.filter(d, (_, v) { v > 5 })) == 5,
	)
	assert(dict.take(d, [1, 2, 99]) == dict.from_list([(1, 1), (2, 2)]))
	assert(
		dict.size(dict.drop(d, [1, 2, 99])) == 8,
	)
})

test("same_entries_empty_test", () {
	assert(
		dict.same_entries(dict.new(), dict.new()),
	)
	assert(
		core.not(
			dict.same_entries(dict.new(), dict.from_list([(1, 1)])),
		),
	)
	assert(
		core.not(
			dict.same_entries(dict.from_list([(1, 1)]), dict.new()),
		),
	)
})

test("same_entries_insert_order_test", () {
	pairs = list.map(list.range(0, 199), (i) { (i, i * 3) })
	forward = dict.from_list(pairs)
	backward = dict.from_list(list.reverse(pairs))
	assert(dict.same_entries(forward, backward))
	assert(dict.same_entries(backward, forward))
	assert(dict.same_entries(forward, forward))
	// Deleting and putting back gives the same content.
	again = forward |> dict.delete(7) |> dict.insert(7, 21)
	assert(dict.same_entries(forward, again))
})

test("same_entries_different_value_test", () {
	a = dict.from_list([("a", 1), ("b", 2)])
	b = dict.from_list([("b", 3), ("a", 1)])
	assert(
		core.not(dict.same_entries(a, b)),
	)
	assert(
		core.not(dict.same_entries(b, a)),
	)
})

test("same_entries_missing_and_extra_keys_test", () {
	a = dict.from_list([("a", 1), ("b", 2)])
	extra = dict.insert(a, "c", 3)
	assert(
		core.not(dict.same_entries(a, extra)),
	)
	assert(
		core.not(dict.same_entries(extra, a)),
	)
	// Same size, but one key differs.
	other = dict.from_list([("a", 1), ("c", 2)])
	assert(
		core.not(dict.same_entries(a, other)),
	)
	assert(
		core.not(dict.same_entries(other, a)),
	)
})

// "f3zx" and "0pad" have the same 32-bit `core.hash`, so a dict keeps them in
// one node in the order they were put in. `==` sees that order;
// `same_entries` does not.
test("same_entries_colliding_keys_test", () {
	assert(core.hash("f3zx") == core.hash("0pad"))
	a = dict.new() |> dict.insert("f3zx", 1) |> dict.insert("0pad", 2)
	b = dict.new() |> dict.insert("0pad", 2) |> dict.insert("f3zx", 1)
	assert(a != b)
	assert(dict.same_entries(a, b))
	assert(dict.same_entries(b, a))
	assert(
		core.not(
			dict.same_entries(a, dict.insert(b, "0pad", 3)),
		),
	)
	list.each([a, b], (d) {
		assert(dict.size(d) == 2)
		assert(dict.get(d, "f3zx") == Some(1))
		assert(dict.get(d, "0pad") == Some(2))
		assert(dict.contains(d, "f3zx"))
		without_first = dict.delete(d, "f3zx")
		assert(dict.get(without_first, "f3zx") == None())
		assert(dict.get(without_first, "0pad") == Some(2))
		assert(dict.size(without_first) == 1)
		without_second = dict.delete(d, "0pad")
		assert(dict.get(without_second, "0pad") == None())
		assert(dict.get(without_second, "f3zx") == Some(1))
		assert(dict.size(without_second) == 1)
	})
	// After deleting one colliding key, the dicts are `==` again.
	assert(dict.delete(a, "0pad") == dict.delete(b, "0pad"))
})
