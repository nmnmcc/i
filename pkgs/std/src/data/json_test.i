// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	std/data/json,
	std/data/math,
	std/data/schemas,
	std/data/strings,
	(#None, #Some) = std/options,
	std/testing,
)

(
	json_is_read,
	numbers_are_integers_if_they_fit,
	json_is_written,
	json_is_written_on_lines,
	what_is_written_is_read_again,
	an_object_has_members,
	values_have_kinds,
	a_mistake_has_a_place,
	half_of_a_surrogate_pair_is_no_text,
	json_can_be_deep,
	every_value_is_read_as_it_was_written,
)

json_is_read = () {
	value = json.parse(" {\"b\": [1, true, null, \"x\\ny\\u00e9\"], \"a\": {}, \"b\": []} ")
	testing.equal(value, json.object(a = json.object(), b = arrays.of()))
	items = arrays.of(1, #False(), json.#Null(), "x\nyé")
	testing.equal(json.parse("[1, false, null, \"x\\ny\\u00e9\"]"), items)
}

numbers_are_integers_if_they_fit = () {
	testing.equal(json.parse("[2, 2.0, -3, 1e3]"), arrays.of(2, 2.0, -3, 1000.0))
	testing.equal(json.parse("9223372036854775807"), math.max_int)
	testing.equal(json.parse("9223372036854775808"), 9.223372036854775808e18)
}

json_is_written = () {
	value = json.object(b = arrays.of(1, 2.0, 1.0e30, #True(), json.#Null()), a = "\"é\"\n")
	testing.equal(json.stringify(value), "{\"a\":\"\\\"é\\\"\\n\",\"b\":[1,2.0,1E+30,true,null]}")
	testing.equal(json.stringify("\"é😀☃\u{1}"), "\"\\\"é😀☃\\u0001\"")
	testing.equal(testing.panics(() { json.stringify(math.nan) }), "json.stringify: JSON has no NaN.")
}

json_is_written_on_lines = () {
	value = json.object(a = arrays.of(1, 2), b = arrays.of(), c = json.object(d = 1))
	expected = arrays.of(
		"{",
		"  \"a\": [",
		"    1,",
		"    2",
		"  ],",
		"  \"b\": [],",
		"  \"c\": {",
		"    \"d\": 1",
		"  }",
		"}",
	)
	testing.equal(strings.lines(json.stringify(value, indent = "  ")), expected)
}

what_is_written_is_read_again = () {
	values : Array[json.Json] = arrays.of(
		json.#Null(),
		-0.0,
		0.1,
		5.0e-324,
		"</script> \u{0} 😀",
		arrays.of(arrays.of(), json.object()),
		json.object(("", 1), ("a b", 2)),
	)
	testing.each(values, (value) {
		testing.equal(json.parse(json.stringify(value)), value)
		testing.equal(json.parse(json.stringify(value, indent = "\t")), value)
	})
}

an_object_has_members = () {
	value = json.object(a = 1, b = "c")
	testing.equal(value, json.object(b = "c", a = 1))
	testing.equal((json.get(value, "a"), json.get(value, "z")), (#Some(1), #None()))
	testing.equal(json.get("text", "a"), #None())
}

values_have_kinds = () {
	testing.equal(json.kind(json.#Null()), "null")
	testing.equal(json.kind(#True()), "a boolean")
	testing.equal((json.kind(1), json.kind(1.0)), ("an integer", "a number"))
	testing.equal((json.kind(""), json.kind(arrays.of()), json.kind(maps.empty())), ("a string", "an array", "an object"))
}

a_mistake_has_a_place = () {
	cases = arrays.of(
		(text = "", line = 1, column = 1),
		(text = "{\n  \"a\": tru }", line = 2, column = 11),
		(text = "[1, 2", line = 1, column = 6),
		(text = "[\"é\", x]", line = 1, column = 7),
		(text = "[1,\n\"é\", 1e999]", line = 2, column = 6),
		(text = "1 2", line = 1, column = 3),
	)
	testing.each(cases, ((text, line, column)) {
		found = testing.raises(() { json.parse(text) })
		testing.equal((found.line, found.column), (line, column))
	})
}

// A text from outside can write one. .NET throws an exception when it reads such a string.
half_of_a_surrogate_pair_is_no_text = () {
	expected = (column : Int) { json.#InvalidJson(message = "The string is not valid text.", line = 1, column = column) }
	testing.equal(testing.raises(() { json.parse("[\"\\ud83d\"]") }), expected(2))
	testing.equal(testing.raises(() { json.parse("{\"\\ud83d\": 1}") }), expected(3))
	testing.equal(json.parse("\"\\ud83d\\ude00\""), "😀")
	testing.equal(json.stringify(strings.at("😀", 0)), "\"�\"")
}

json_can_be_deep = () {
	nested = (depth : Int) { strings.repeat("[", depth) <> strings.repeat("]", depth) }
	testing.equal(json.stringify(json.parse(nested(512))), nested(512))
	testing.equal(testing.raises(() { json.parse(nested(513)) }).line, 1)
}

every_value_is_read_as_it_was_written = () {
	testing.property(schemas.anything, (value) {
		testing.equal(json.parse(json.stringify(value)), value)
		testing.equal(json.parse(json.stringify(value, indent = "  ")), value)
	})
}
