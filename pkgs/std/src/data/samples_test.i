// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	(not, show) = std/core,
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
	a_schema_that_refuses_its_own_shape_stops_the_program,
	every_format_has_texts,
	a_mistake_in_a_pattern_is_named,
)

#Leaf = (Int)
#Node = (left = Tree, right = Tree)
Tree = #Leaf | #Node

tree = () -> schemas.#Schema[Tree] { @schemas.of(#Node(left = schemas.lazy(tree), right = schemas.lazy(tree)), #Leaf(schemas.int)) }

// One of each kind of data.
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
	even     = schemas.int |> schemas.check("Expected an even number.", (n) { n % 2 == 0 }),
	children = schemas.optional(tree()),
))

// Always chooses 0.
simplest = random.#Random(below = (_) { 0 })

many = [A](described : schemas.#Schema[A], count : Int = 500) <- (_ : random.#Random) -> Array[A] {
	arrays.init(count, (_) { samples.of(described) })
}

the_simplest_choices_give_the_simplest_value = () {
	value = samples.of(everything) <- (simplest)
	testing.equal((value.number, value.ratio, value.flag, value.text), (0, 0.0, #False(), ""))
	testing.equal(
		(value.data, value.any, value.list, value.by_name),
		(bytes.empty(), json.#Null(), arrays.of(), maps.empty()),
	)
	testing.equal((value.pair, value.choice, value.usual, value.children), ((0, ""), "a", 3, #None()))
	testing.equal(
		(time.format(value.moment), value.short, value.few, value.even),
		("1970-01-01T00:00:00Z", "aa", arrays.of(0), 0),
	)
	testing.equal(samples.of(schemas.int |> schemas.minimum(5)) <- (simplest), 5)
	testing.equal(samples.of(schemas.int |> schemas.maximum(-5)) <- (simplest), -5)
}

// 'samples.of' stops the program if it is not so.
a_schema_accepts_its_samples = () { testing.equal(arrays.length(many(everything)), 500) }

samples_are_varied = () {
	texts = many(schemas.string)
	testing.each(arrays.of("a", "\"", "\n", "\u{0}", "é", "😀"), (part) {
		testing.check(arrays.exists(texts, (text) { strings.contains(text, part) }), "No text contains '" <> part <> "'.")
	})
	lists = many(schemas.array(schemas.int))
	testing.check(arrays.exists(lists, arrays.is_empty), "No array is empty.")
	testing.check(arrays.exists(lists, (list) { arrays.length(list) > 20 }), "No array has more than 20 elements.")
	numbers = many(schemas.int)
	small = arrays.count(numbers, (n) { math.max(n, 0 - math.max(n, -100)) <= 100 })
	testing.check(small > 50, "Only " <> show(small) <> " of the numbers are small.")
	// The same choices give the same values.
	draw = () { random.seeded(1, () { many(everything, count = 3) }) }
	testing.equal(draw(), draw())
}

numbers_reach_their_bounds = () {
	bounds = arrays.of(
		(low = math.min_int, high = math.max_int),
		(low = -3, high = 4),
		(low = 7, high = 7),
		(low = 5, high = math.max_int),
		(low = math.min_int, high = -5),
	)
	testing.each(bounds, ((low, high)) {
		integers = many(schemas.int |> schemas.minimum(low) |> schemas.maximum(high))
		testing.equal((arrays.min(integers), arrays.max(integers)), (#Some(low), #Some(high)))
	})
	floats = many(schemas.float |> schemas.minimum(-1.5) |> schemas.maximum(0.25))
	testing.equal((arrays.min(floats), arrays.max(floats)), (#Some(-1.5), #Some(0.25)))
}

depth = (#Leaf(_)) -> Int { 0 } & (#Node(left = left, right = right)) -> Int { 1 + math.max(depth(left), depth(right)) }

recursive_data_comes_to_an_end = () {
	depths = arrays.map(many(tree()), depth)
	testing.equal(arrays.min(depths), #Some(0))
	deepest = arrays.max(depths) |> options.default_value(0)
	testing.check(deepest > 2 && deepest < 10, "The deepest tree has a depth of " <> show(deepest) <> ".")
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
		(pattern) {
			texts = many(schemas.string |> schemas.pattern(pattern), count = 50)
			testing.equal(arrays.filter(texts, (text) { not(regex.is_match(text, pattern)) }), arrays.of())
		},
	)
	// Text around the match is a part of what the pattern accepts.
	around = many(schemas.string |> schemas.pattern("b"))
	testing.check(arrays.exists(around, (text) { strings.length(text) > 3 }), "No text has anything around the 'b'.")
}

a_pattern_without_texts_stops_the_program = () {
	testing.each(
		arrays.of(
			(pattern = "(a)\\1", construct = "'\\1'"),
			(pattern = "\\p{L}", construct = "'\\p'"),
			(pattern = "[^\\w\\W]", construct = "a class that excludes every usual character"),
		),
		((pattern, construct)) {
			testing.equal(
				testing.panics(() { samples.of(schemas.string |> schemas.pattern(pattern)) }),
				"samples.of: no text is made for the pattern '" <> pattern <> "', because of " <> construct <> ".",
			)
		},
	)
}

a_check_that_accepts_nothing_stops_the_program = () {
	testing.equal(
		testing.panics(() { samples.of(schemas.int |> schemas.check("Never.", (_) { #False() })) }),
		"samples.of: a check of the schema refused 1,000 values in a row. Bounds or a pattern would guide the choice.",
	)
}

a_schema_that_refuses_its_own_shape_stops_the_program = () {
	odd = schemas.#Schema(shape = schemas.int.shape, read = schemas.string.read, write = schemas.string.write)
	testing.equal(
		testing.panics(() { samples.of(odd) }),
		"samples.of: the schema does not accept what its shape says. $: Expected a string, but found an integer.",
	)
}

every_format_has_texts = () {
	formats = arrays.of(
		(format = "byte", pattern = "^[A-Za-z0-9+/]*=*$"),
		(format = "date", pattern = "^\\d{4}-\\d\\d-\\d\\d$"),
		(format = "date-time", pattern = "^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\d(\\.\\d+)?Z$"),
		(format = "email", pattern = "^[^@ ]+@[^@ ]+$"),
		(format = "uri", pattern = "^https?://[^ ]+$"),
		(format = "uuid", pattern = "^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$"),
	)
	testing.each(formats, ((format, pattern)) {
		texts = many(schemas.string |> schemas.format(format))
		distinct = arrays.length(arrays.distinct(texts))
		testing.check(distinct > 50, "Only " <> show(distinct) <> " of the texts differ.")
		testing.equal(arrays.filter(texts, (text) { not(regex.is_match(text, pattern)) }), arrays.of())
	})
}

a_mistake_in_a_pattern_is_named = () {
	testing.each(arrays.of("a)", "(a", "[a", "a\\", "(?P<n>a)"), (pattern) {
		testing.contains(testing.panics(() { samples.of(schemas.string |> schemas.pattern(pattern)) }), pattern)
	})
}
