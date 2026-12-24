// SPDX-License-Identifier: GPL-3.0-or-later
// Uses the modules of the standard library.

core_functions = () {
	// core
	n = 4
	print(@if(n % 2 == 0, "even", "odd"))
	print(show((compare(1, 2), compare("b", "a"), compare(arrays.of(1, 2), arrays.of(1, 2)), compare(#False(), #True()))))
	testing.equal(hash((1, "a")), hash((1, "a")))
	print(show((to_float(3), to_int(3.9), not(#True()))))
}

array_functions = () {
	xs = arrays.range(1, 11)
	print(show(xs))
	print(show(arrays.fold(xs, 0, (total : Int, x : Int) { total + x })))
	print(show((arrays.sum(xs), arrays.sum_float(arrays.of(1.5, 2.5)), arrays.length(xs))))
	print(show(arrays.map(xs, (x : Int) { x * x })))
	print(show(arrays.filter(xs, (x : Int) { x % 3 == 0 })))
	print(show(arrays.flat_map(arrays.of(1, 2), (x : Int) { arrays.of(x, x) })))
	print(show((arrays.get(xs, 0), arrays.get(xs, 100), arrays.first(xs), arrays.last(xs))))
	print(show(arrays.init(3, (i : Int) { "#" <> show(i) })))
	print(show(arrays.scan(arrays.of(1, 2, 3), 0, (s : Int, x : Int) { s + x })))
	print(show((arrays.concat(arrays.of(arrays.of(1), arrays.of(2, 3), arrays.of())), arrays.append(arrays.of(1), arrays.of(2)), arrays.slice(xs, 8, 5))))
	print(show((arrays.reverse(arrays.of(1, 2, 3)), arrays.set(arrays.of(1, 2, 3), 1, 9))))
	print(show(arrays.sort(arrays.of(3, 1, 2))))
	print(show(arrays.sort_by(arrays.of("ccc", "a", "bb"), strings.length)))
	print(show(arrays.sort_descending(arrays.of(2, 3, 1))))
	print(show(arrays.distinct(arrays.of((1, "a"), (2, "b"), (1, "a")))))
	print(show(arrays.group_by(arrays.of(1, 2, 3, 4, 5), (x : Int) { x % 2 })))
	print(show(arrays.partition(arrays.of(1, 2, 3, 4, 5), (x : Int) { x > 2 })))
	print(show((arrays.find(arrays.of(1, 2, 3), (x : Int) { x > 1 }), arrays.find_index(arrays.of(1, 2, 3), (x : Int) { x > 5 }))))
	print(show((arrays.exists(arrays.of(1, 2), (x : Int) { x == 2 }), arrays.forall(arrays.of(1, 2), (x : Int) { x > 1 }), arrays.contains(arrays.of(1), 1), arrays.count(arrays.of(1, 2, 3), (x : Int) { x != 2 }))))
	print(show((arrays.zip(arrays.of(1, 2, 3), arrays.of("a", "b")), arrays.chunks(arrays.of(1, 2, 3, 4, 5), 2), arrays.windows(arrays.of(1, 2, 3), 2), arrays.windows(arrays.of(1), 2))))
	print(show((arrays.max(arrays.of(3, 9, 2)), arrays.min(arrays.of("b", "a")), arrays.max_by(arrays.of((1, 5), (2, 3)), (p : (Int, Int)) { p.1 }))))
	print(show((arrays.take_while(arrays.of(1, 2, 3, 1), (x : Int) { x < 3 }), arrays.skip_while(arrays.of(1, 2, 3, 1), (x : Int) { x < 3 }))))
	arrays.each_indexed(arrays.of("x", "y"), (i : Int, s : String) { print(show(i) <> "=" <> s) })
}

string_functions = () {
	s = "Hello, World"
	print(show((strings.length(s), strings.to_upper(s), strings.split(s, ", "), strings.index_of(s, "o"), strings.last_index_of(s, "o"))))
	print(strings.join(arrays.of("a", "b", "c"), "-") <> "|" <> strings.pad_start("7", 3, "0") <> "|" <> strings.reverse("abc") <> "|" <> strings.repeat("ab", 3))
	print(show((strings.lines("a\nb\n"), strings.words("  one  two "), strings.chars("hi"), strings.codes("A"), strings.from_codes(arrays.of(72, 105)))))
	print(show((strings.parse_int("-42"), strings.parse_int("4x"), strings.parse_float("2.5"), strings.format(3.14159, 2))))
	print(show((strings.slice(s, 7, 100), strings.contains(s, "World"), strings.starts_with(s, "He"), strings.replace(s, "l", "L"), strings.trim("  x "))))
}

math_functions = () {
	print(show((math.abs(-3), math.abs(-2.5), math.min(1, 2), math.max(1.5, 0.5), math.clamp(15, 0, 10), math.gcd(12, 18))))
	print(show((math.power(2, 10), math.sqrt(2.0), math.floor(-1.5), math.ceil(1.5), math.round(2.5), math.pi)))
	print(show((math.bit_and(12, 10), math.shift_left(1, 40), math.wrapping_multiply(9223372036854775807, 3), math.min_int, math.is_nan(math.nan))))
}

collections = () {
	ages = maps.of_array(arrays.of(("bo", 7), ("al", 9), ("cy", 5)))
	more = maps.insert(ages, "di", 11)
	print(show((maps.size(more), maps.get(more, "al"), maps.get(more, "zz"), maps.get_or(more, "zz", 0), maps.contains_key(more, "bo"))))
	print(show(maps.to_array(more)))
	print(show((maps.keys(maps.remove(more, "al")), maps.values(maps.map_values(more, (a : Int) { a * 2 })), maps.min(more), maps.max(more))))
	print(show(maps.of_array(arrays.of((1, 2), (3, 4))) == maps.of_array(arrays.of((3, 4), (1, 2)))))
	big = arrays.fold(arrays.range(0, 100000), maps.of_array(arrays.of((0, 0))), (m : #Map[Int, Int], i : Int) { maps.insert(m, i, i * i) })
	print(show((maps.size(big), maps.get(big, 99999), arrays.length(maps.keys(maps.filter(big, (k : Int, _v : Int) { k % 2 == 0 }))))))
	a = sets.of_array(arrays.of(1, 2, 3))
	b = sets.of_array(arrays.of(3, 4))
	print(show((sets.to_array(sets.union(a, b)), sets.to_array(sets.intersect(a, b)), sets.to_array(sets.difference(a, b)), sets.is_subset(b, a))))
	l = lists.of_array(arrays.of(5, 3, 8))
	print(show((l, lists.length(l), lists.head(l), lists.to_array(lists.sort(l)), lists.to_array(lists.map(l, (x : Int) { x + 1 })), lists.sum(lists.range(0, 100)))))
}

services = () {
	print(show(catch(() { raise("bad") })))
	print(show(catch(() {
		arrays.map(arrays.of(1, 2, 3), (x : Int) { @if(x > 1, raise("too big: " <> show(x)), x) })
	})))
	(result, final) = states.run(0, () <- (total : #State[Int]) {
		arrays.each(arrays.range(0, 1000), (i : Int) { total.put(total.get() + i) })
		total.get()
	})
	print(show((result, final)))
	print(show(coroutines.collect((yield : (Int) -> ()) {
		yield(1)
		yield(2)
	})))
	step = start((pause : (Int) -> Int) { pause(1) + pause(2) })
	print(show(coroutines.drive(step, (n : Int) { n * 10 })))
	print(show(random.seeded(1, () { (random.int(0, 100), random.int(0, 100)) })))
	print(show(random.seeded(7, () { random.shuffle(arrays.of(1, 2, 3, 4, 5)) })))
	print(show((results.collect(arrays.of(#Ok(1), #Ok(2))), results.collect(arrays.of(#Ok(1), #Error("x"), #Error("y"))))))
	print(show((options.map(#Some(2), (x : Int) { x + 1 }), options.default_value(#None(), 5))))
	catch(() { files.read("no/such/file") })
	|> (#Ok(_)) { print("read") } & (#Error(_)) { print("cannot read") }
	print(show(testing.raises(() { raise(7) })))
	testing.equal(lists.to_array(lists.reverse(lists.of_array(arrays.of(1, 2)))), arrays.of(2, 1))
}

// Every service of the host has another value that needs nothing from the host, so a test is exact and fast.
fakes = () {
	captured = console.capture("first\nsecond", () {
		console.read_line() |> (#Some(line)) { print("read " <> line) } & (#None()) { () }
		console.write(console.read_all())
		console.print_error("warned")
		console.read_line()
	})
	print(show(captured))
	kept = files.memory(arrays.of(("notes/a.txt", "one")), () {
		files.write("notes/b.txt", "two")
		files.append("notes/a.txt", " more")
		files.delete("no/such/file")
		(files.list("notes"), files.read_lines("notes/a.txt"), files.exists("notes/b.txt"), files.exists("notes"))
	})
	print(show(kept))
	missing = files.memory(arrays.of(), () { catch(() { files.read("gone") }) })
	print(show(missing))
	parted = files.memory(arrays.of(), () {
		files.write_chunks("a", (write) {
			write(encoding.to_utf8("ab"))
			write(encoding.to_utf8("cd"))
		})
		files.read_chunks("a", (part : Bytes) { print(encoding.from_utf8_lossy(part)) })
		files.read("a")
	})
	print(show(parted.value))
	print(show(clock.virtual(1000, () {
		clock.elapsed(() {
			clock.sleep(250)
			clock.now()
		})
	})))
	print(show(log.capture(() {
		log.prefixed("db: ", () { log.warn("slow") })
		log.debug("details")
	})))
	print(show(log.silent(() {
		log.error("unheard")
		1
	})))
	print(show(process.fixed(arrays.of("x"), arrays.of(("HOME", "/h")), () {
		(process.arguments(), process.variable("HOME"), process.variable("NO"))
	})))
}

// A cleanup runs when its body returns and when it raises.
cleanups = () {
	ensure(() { print("body") }, () { print("cleanup") })
	print(show(catch(() { ensure(() { raise("boom") }, () { print("cleanup after a failure") }) })))
}

main = () {
	fakes()
	cleanups()
	core_functions()
	array_functions()
	string_functions()
	math_functions()
	collections()
	services()
}
