// SPDX-License-Identifier: GPL-3.0-or-later
// Uses the modules of the standard library.

core_functions = () {
	// core
	n = 4
	print(@if(n % 2 == 0, "even", "odd"))
	print(show((compare(1, 2), compare("b", "a"), compare([1, 2], [1, 2]), compare(#False(), #True()))))
	testing.equal(hash((1, "a")), hash((1, "a")))
	print(show((to_float(3), to_int(3.9), not(#True()))))
}

array_functions = () {
	xs = arrays.range(1, 11)
	print(show(xs))
	print(show(arrays.fold(xs, 0, (total : Int, x : Int) { total + x })))
	print(show((arrays.sum(xs), arrays.sum_float([1.5, 2.5]), arrays.length(xs))))
	print(show(arrays.map(xs, (x : Int) { x * x })))
	print(show(arrays.filter(xs, (x : Int) { x % 3 == 0 })))
	print(show(arrays.flat_map([1, 2], (x : Int) { [x, x] })))
	print(show((arrays.get(xs, 0), arrays.get(xs, 100), arrays.first(xs), arrays.last(xs))))
	print(show(arrays.init(3, (i : Int) { "#" <> show(i) })))
	print(show(arrays.scan([1, 2, 3], 0, (s : Int, x : Int) { s + x })))
	print(show((arrays.concat([[1], [2, 3], []]), arrays.append([1], [2]), arrays.slice(xs, 8, 5))))
	print(show((arrays.reverse([1, 2, 3]), arrays.set([1, 2, 3], 1, 9))))
	print(show(arrays.sort([3, 1, 2])))
	print(show(arrays.sort_by(["ccc", "a", "bb"], strings.length)))
	print(show(arrays.sort_descending([2, 3, 1])))
	print(show(arrays.distinct([(1, "a"), (2, "b"), (1, "a")])))
	print(show(arrays.group_by([1, 2, 3, 4, 5], (x : Int) { x % 2 })))
	print(show(arrays.partition([1, 2, 3, 4, 5], (x : Int) { x > 2 })))
	print(show((arrays.find([1, 2, 3], (x : Int) { x > 1 }), arrays.find_index([1, 2, 3], (x : Int) { x > 5 }))))
	print(show((arrays.exists([1, 2], (x : Int) { x == 2 }), arrays.forall([1, 2], (x : Int) { x > 1 }), arrays.contains([1], 1), arrays.count([1, 2, 3], (x : Int) { x != 2 }))))
	print(show((arrays.zip([1, 2, 3], ["a", "b"]), arrays.chunks([1, 2, 3, 4, 5], 2), arrays.windows([1, 2, 3], 2), arrays.windows([1], 2))))
	print(show((arrays.max([3, 9, 2]), arrays.min(["b", "a"]), arrays.max_by([(1, 5), (2, 3)], (p : (Int, Int)) { p.1 }))))
	print(show((arrays.take_while([1, 2, 3, 1], (x : Int) { x < 3 }), arrays.skip_while([1, 2, 3, 1], (x : Int) { x < 3 }))))
	arrays.each_indexed(["x", "y"], (i : Int, s : String) { print(show(i) <> "=" <> s) })
}

string_functions = () {
	s = "Hello, World"
	print(show((strings.length(s), strings.to_upper(s), strings.split(s, ", "), strings.index_of(s, "o"), strings.last_index_of(s, "o"))))
	print(strings.join(["a", "b", "c"], "-") <> "|" <> strings.pad_start("7", 3, "0") <> "|" <> strings.reverse("abc") <> "|" <> strings.repeat("ab", 3))
	print(show((strings.lines("a\nb\n"), strings.words("  one  two "), strings.chars("hi"), strings.codes("A"), strings.from_codes([72, 105]))))
	print(show((strings.parse_int("-42"), strings.parse_int("4x"), strings.parse_float("2.5"), strings.format(3.14159, 2))))
	print(show((strings.slice(s, 7, 100), strings.contains(s, "World"), strings.starts_with(s, "He"), strings.replace(s, "l", "L"), strings.trim("  x "))))
}

math_functions = () {
	print(show((math.abs(-3), math.abs(-2.5), math.min(1, 2), math.max(1.5, 0.5), math.clamp(15, 0, 10), math.gcd(12, 18))))
	print(show((math.power(2, 10), math.sqrt(2.0), math.floor(-1.5), math.ceil(1.5), math.round(2.5), math.pi)))
	print(show((math.bit_and(12, 10), math.shift_left(1, 40), math.wrapping_multiply(9223372036854775807, 3), math.min_int, math.is_nan(math.nan))))
}

collections = () {
	ages = maps.of_array([("bo", 7), ("al", 9), ("cy", 5)])
	more = maps.insert(ages, "di", 11)
	print(show((maps.size(more), maps.get(more, "al"), maps.get(more, "zz"), maps.get_or(more, "zz", 0), maps.contains_key(more, "bo"))))
	print(show(maps.to_array(more)))
	print(show((maps.keys(maps.remove(more, "al")), maps.values(maps.map_values(more, (a : Int) { a * 2 })), maps.min(more), maps.max(more))))
	print(show(maps.of_array([(1, 2), (3, 4)]) == maps.of_array([(3, 4), (1, 2)])))
	big = arrays.fold(arrays.range(0, 100000), maps.of_array([(0, 0)]), (m : #Map(Int, Int), i : Int) { maps.insert(m, i, i * i) })
	print(show((maps.size(big), maps.get(big, 99999), arrays.length(maps.keys(maps.filter(big, (k : Int, v : Int) { k % 2 == 0 }))))))
	a = sets.of_array([1, 2, 3])
	b = sets.of_array([3, 4])
	print(show((sets.to_array(sets.union(a, b)), sets.to_array(sets.intersect(a, b)), sets.to_array(sets.difference(a, b)), sets.is_subset(b, a))))
	l = lists.of_array([5, 3, 8])
	print(show((l, lists.length(l), lists.head(l), lists.to_array(lists.sort(l)), lists.to_array(lists.map(l, (x : Int) { x + 1 })), lists.sum(lists.range(0, 100)))))
}

services = () {
	print(show(catch(() { raise("bad") })))
	print(show(catch(() {
		arrays.map([1, 2, 3], (x : Int) { @if(x > 1, raise("too big: " <> show(x)), x) })
	})))
	(result, final) = states.run(0, () <- (total : #State(Int)) {
		arrays.each(arrays.range(0, 1000), (i : Int) { total.put(total.get() + i) })
		total.get()
	})
	print(show((result, final)))
	print(show(coroutines.collect((yield : (Int) -> ()) { yield(1)
		yield(2) })))
	step = start((pause : (Int) -> Int) { pause(1) + pause(2) })
	print(show(coroutines.drive(step, (n : Int) { n * 10 })))
	(a, r) = random.int(random.seed(1), 0, 100)
	(b, _) = random.int(r, 0, 100)
	(shuffled, _) = random.shuffle(random.seed(7), [1, 2, 3, 4, 5])
	print(show((a, b, shuffled)))
	print(show((results.collect([#Ok(1), #Ok(2)]), results.collect([#Ok(1), #Error("x"), #Error("y")]))))
	print(show((options.map(#Some(2), (x : Int) { x + 1 }), options.default_value(#None(), 5))))
	catch(() { io.read_file("no/such/file") })
	|> (#Ok(_)) { print("read") } & (#Error(_)) { print("cannot read") }
	print(show(testing.raises(() { raise(7) })))
	testing.equal(lists.to_array(lists.reverse(lists.of_array([1, 2]))), [2, 1])
}

main = () {
	core_functions()
	array_functions()
	string_functions()
	math_functions()
	collections()
	services()
}
