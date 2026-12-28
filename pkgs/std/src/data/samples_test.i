// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	(show) = std/core,
	std/data/bytes,
	std/data/json,
	std/data/math,
	std/data/regex,
	std/data/samples,
	std/data/schemas,
	std/data/strings,
	(#None, #Some) = std/options,
	std/system/random,
	std/system/time,
	std/testing,
)

(
	the_simplest_choices_give_the_simplest_value,
	a_schema_accepts_its_samples,
	samples_are_varied,
	numbers_reach_their_bounds,
	recursive_data_comes_to_an_end,
	a_pattern_has_texts,
	a_pattern_without_texts_stops_the_program,
	a_check_that_accepts_nothing_stops_the_program,
	every_format_has_texts,
	a_mistake_in_a_pattern_is_named,
)

#Leaf = (Int)
#Node = (left = Tree, right = Tree)
Tree = #Leaf | #Node

tree = () -> schemas.#Schema[Tree] { @schemas.of(#Node(left = schemas.lazy(tree), right = schemas.lazy(tree)), #Leaf(schemas.int)) }

// One of each kind of data, which the tests of the library also use.
everything = @schemas.of((
	number   = schemas.int,
	ratio    = schemas.float,
	flag     = schemas.bool,
	text     = schemas.string,
	data     = schemas.bytes,
	any      = schemas.anything,
	list     = schemas.array(schemas.optional(schemas.int)),
	by_name  = schemas.dictionary(schemas.array(schemas.string)),
	pair     = @schemas.of((schemas.int, schemas.string)),
	choice   = schemas.one_of("a", "b"),
	usual    = schemas.default(schemas.int, 3),
	moment   = time.schema,
	lasts    = time.duration_schema,
	short    = schemas.string |> schemas.min_length(2) |> schemas.max_length(4),
	few      = schemas.array(schemas.int) |> schemas.min_items(1) |> schemas.max_items(2),
	even     = schemas.int |> schemas.check((n) { n % 2 == 0 }, "Expected an even number."),
	children = schemas.optional(tree()),
))

// Always chooses 0.
simplest = random.#Random(below = (_) { 0 })

many = [A](described : schemas.#Schema[A], count : Int = 500) <- (_ : random.#Random) -> Array[A] {
	arrays.init(count, (_ : Int) { samples.of(described) })
}

the_simplest_choices_give_the_simplest_value = () {
	found = samples.of(everything) <- (simplest)
	testing.equal((found.number, found.ratio, found.flag, found.text), (0, 0.0, #False(), ""))
	testing.equal((found.data, found.any, found.list, found.by_name), (bytes.empty(), json.#Null(), arrays.of(), maps.empty()))
	testing.equal((found.pair, found.choice, found.usual, found.children), ((0, ""), "a", 3, #None()))
	testing.equal((time.format(found.moment), found.short, found.few, found.even), ("1970-01-01T00:00:00Z", "aa", arrays.of(0), 0))
	testing.equal(samples.of(schemas.int |> schemas.minimum(5)) <- (simplest), 5)
	testing.equal(samples.of(schemas.int |> schemas.maximum(-5)) <- (simplest), -5)
}

// 'samples.of' stops the program if it is not so.
a_schema_accepts_its_samples = () { testing.equal(arrays.length(many(everything)), 500) }

samples_are_varied = () {
	texts = many(schemas.string)
	testing.each(arrays.of("a", "\"", "\n", "\u{0}", "é", "😀"), (part : String) {
		testing.check(arrays.exists(texts, (text) { strings.contains(text, part) }), "No text contains it.")
	})
	lists = many(schemas.array(schemas.int))
	testing.check(arrays.exists(lists, (list) { arrays.is_empty(list) }), "An array can be empty.")
	testing.check(arrays.exists(lists, (list) { arrays.length(list) > 20 }), "An array can be long.")
	small = many(schemas.int)
	testing.check(arrays.count(small, (n) { math.max(n, 0 - math.max(n, -100)) <= 100 }) > 50, "Small numbers are not rare.")
	// The same choices give the same values.
	draw = () { random.seeded(1, () { many(everything, count = 3) }) }
	testing.equal(draw(), draw())
}

numbers_reach_their_bounds = () {
	testing.each(arrays.of((math.min_int, math.max_int), (-3, 4), (7, 7), (5, math.max_int), (math.min_int, -5)), ((low, high)) {
		found = many(schemas.int |> schemas.minimum(low) |> schemas.maximum(high))
		testing.equal((arrays.min(found), arrays.max(found)), (#Some(low), #Some(high)))
	})
	found = many(schemas.float |> schemas.minimum(-1.5) |> schemas.maximum(0.25))
	testing.equal((arrays.min(found), arrays.max(found)), (#Some(-1.5), #Some(0.25)))
}

depth = (#Leaf(_)) -> Int { 0 } & (#Node(left = left, right = right)) -> Int { 1 + math.max(depth(left), depth(right)) }

recursive_data_comes_to_an_end = () {
	depths = arrays.map(many(tree()), depth)
	testing.equal(arrays.min(depths), #Some(0))
	testing.check(arrays.max(depths) |> (#Some(most)) { most > 2 && most < 10 } & (#None()) { #False() }, "Some are deep.")
}

a_pattern_has_texts = () {
	testing.each(
		arrays.of(
			"^97[89]-[0-9]{10}$",
			"^[^@ ]+@[^@ ]+$",
			"^https?://",
			"b+",
			"^(a|bc|)$",
			"^(?:x{2}|y{2,}|z{2,3}){2}$",
			"^(?<year>\\d{4})-(?'month'\\d\\d)$",
			"^\\w+?\\s*[^\\w\\s]\\S\\D\\W$",
			"^[\\w.-]+[]a][^]a]$",
			"^(?i)abc(?-i)d$",
			"^(?!ab)[a-c]{2}\\b.$",
			"^(?=.*[A-Z])(?=.*\\d).{8,}(?<=[a-z])$",
			"^\\^\\$\\.\\t\\n$",
			"^x{,2}{$",
			"^.$|^..$",
		),
		(pattern : String) {
			found = many(schemas.string |> schemas.pattern(pattern), count = 50)
			testing.check(arrays.all(found, (text) { regex.is_match(text, pattern) }), show(found))
		},
	)
	// Text around the match is a part of what the pattern accepts.
	around = many(schemas.string |> schemas.pattern("b"))
	testing.check(arrays.exists(around, (text) { strings.length(text) > 3 }), "Something can be around it.")
}

a_pattern_without_texts_stops_the_program = () {
	testing.each(
		arrays.of(
			("(a)\\1", "'\\1'"),
			("\\p{L}", "'\\p'"),
			("[^\\w\\W]", "a class that excludes every usual character"),
		),
		((pattern, what)) {
			testing.equal(
				testing.panics(() { samples.of(schemas.string |> schemas.pattern(pattern)) }),
				"samples: no text is made for the pattern '" <> pattern <> "', because of " <> what <> ".",
			)
		},
	)
}

a_check_that_accepts_nothing_stops_the_program = () {
	said = testing.panics(() { samples.of(schemas.int |> schemas.check((_) { #False() }, "Never.")) })
	testing.check(strings.starts_with(said, "samples: a check of the schema refused 1,000 values in a row."), said)
}

every_format_has_texts = () {
	testing.each(arrays.of("byte", "date", "date-time", "email", "uri", "uuid"), (name : String) {
		found = many(schemas.string |> schemas.format(name))
		testing.check(arrays.length(arrays.distinct(found)) > 50, show(found))
		pattern = name
			|> ("byte") { "^[A-Za-z0-9+/]*=*$" }
			 & ("date") { "^\\d{4}-\\d\\d-\\d\\d$" }
			 & ("date-time") { "^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\d(\\.\\d+)?Z$" }
			 & ("email") { "^[^@ ]+@[^@ ]+$" }
			 & ("uri") { "^https?://[^ ]+$" }
			 & (_) { "^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$" }
		testing.check(arrays.all(found, (text) { regex.is_match(text, pattern) }), show(found))
	})
}

a_mistake_in_a_pattern_is_named = () {
	testing.each(
		arrays.of("a)", "(a", "[a", "a\\", "(?P<n>a)"),
		(pattern : String) {
			message = testing.panics(() { samples.of(schemas.string |> schemas.pattern(pattern)) })
			testing.check(strings.contains(message, pattern), message)
		},
	)
}
