// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(compare, not, show) = std/core,
	std/data/math,
	std/data/schemas,
	std/data/strings,
	(#None, #Some) = std/options,
	std/system/random,
	std/testing,
)

(
	characters_are_code_units,
	parts_are_taken,
	texts_are_split,
	texts_are_joined,
	parts_are_found,
	texts_are_changed,
	texts_are_filled,
	integers_are_read,
	numbers_are_read,
	numbers_are_written,
	characters_have_kinds,
	texts_follow_their_laws,
	the_first_difference_decides_the_order,
	numbers_are_read_as_they_are_shown,
)

characters_are_code_units = () {
	testing.equal(strings.length("héllo"), 5)
	testing.equal(strings.length("😀"), 2)
	testing.equal(strings.at("abc", 1), "b")
	testing.equal(strings.get("abc", 3), #None())
	testing.equal(strings.code_at("A", 0), 65)
	testing.equal(strings.codes("hi"), arrays.of(104, 105))
	testing.equal(strings.from_codes(arrays.of(72, 105)), "Hi")
	testing.equal(strings.chars("hi"), arrays.of("h", "i"))
	testing.check(strings.is_empty(""), "The empty string is not empty.")
	testing.equal(testing.panics(() { strings.at("abc", 3) }), "strings.at: the index 3 is out of range.")
	testing.equal(testing.panics(() { strings.code_at("abc", -1) }), "strings.code_at: the index -1 is out of range.")
	testing.equal(
		testing.panics(() { strings.from_codes(arrays.of(65536)) }),
		"strings.from_codes: 65536 is not the code of a character.",
	)
}

the_first_difference_decides_the_order = () {
	testing.each(arrays.range(0, 13), (length) {
		text = strings.repeat("m", length)
		testing.equal(compare(text, strings.repeat("m", length)), 0)
		testing.equal((compare(text, text <> "a"), compare(text <> "a", text)), (-1, 1))
		testing.each(arrays.range(0, length), (at) {
			other = (units : String) { strings.take(text, at) <> units <> strings.repeat("z", length - at - 1) }
			testing.equal(arrays.map(arrays.of("a", "l", "n", "😀"), (x) { compare(text, other(x)) }), arrays.of(1, 1, -1, -1))
		})
	})
}

// What is outside the string is left out, on both sides.
parts_are_taken = () {
	testing.equal(strings.slice("abcd", 1, 2), "bc")
	testing.equal(strings.slice("abcd", 3, 100), "d")
	testing.equal(strings.slice("abcd", -1, 3), "ab")
	testing.equal(strings.slice("abcd", 1, math.max_int), "bcd")
	testing.equal(strings.slice("abcd", math.min_int, math.min_int), "")
	testing.equal(strings.take("abc", 1), "a")
	testing.equal(strings.skip("abc", 1), "bc")
	testing.equal(strings.take("abc", -1), "")
	testing.equal(strings.skip("abc", -1), "abc")
	testing.equal(strings.take("abc", 9), "abc")
	testing.equal(strings.skip("abc", 9), "")
}

texts_are_split = () {
	testing.equal(strings.split("a, b, ", ", "), arrays.of("a", "b", ""))
	testing.equal(strings.split("", ","), arrays.of(""))
	testing.equal(testing.panics(() { strings.split("a", "") }), "strings.split: the separator is empty.")
	testing.equal(strings.lines("a\nb\r\n\nc"), arrays.of("a", "b", "", "c"))
	testing.equal(strings.lines("a\n"), arrays.of("a"))
	testing.equal(strings.lines(""), arrays.of())
	testing.equal(strings.words("  one \t two\n"), arrays.of("one", "two"))
}

texts_are_joined = () {
	testing.equal(strings.join(arrays.of("a", "b", "c"), "-"), "a-b-c")
	testing.equal(strings.join(arrays.of(), "-"), "")
	testing.equal(strings.concat(arrays.of("a", "b")), "ab")
	testing.equal(strings.repeat("ab", 3), "ababab")
	testing.equal(strings.repeat("ab", 0), "")
	testing.equal(
		testing.panics(() { strings.repeat("a", -1) }),
		"strings.repeat: a string cannot have -1 characters.",
	)
	testing.equal(
		testing.panics(() { strings.repeat("ab", 1000000000) }),
		"strings.repeat: a string cannot have 2000000000 characters.",
	)
}

parts_are_found = () {
	text = "Hello, World"
	testing.equal(strings.index_of(text, "o"), #Some(4))
	testing.equal(strings.last_index_of(text, "o"), #Some(8))
	testing.equal(strings.index_of(text, "x"), #None())
	testing.equal(strings.last_index_of(text, "x"), #None())
	testing.check(strings.contains(text, "World"), "'Hello, World' does not contain 'World'.")
	testing.check(not(strings.starts_with(text, "hello")), "'Hello, World' starts with 'hello'.")
	testing.check(strings.ends_with(text, "ld"), "'Hello, World' does not end with 'ld'.")
}

texts_are_changed = () {
	testing.equal(strings.to_upper("héllo"), "HÉLLO")
	testing.equal(strings.to_lower("HÉLLO"), "héllo")
	testing.equal(strings.replace("a.b.c", ".", ""), "abc")
	testing.equal(testing.panics(() { strings.replace("a", "", "b") }), "strings.replace: the part to replace is empty.")
	testing.equal(strings.trim(" \ta b\n"), "a b")
	testing.equal(strings.trim_start(" a "), "a ")
	testing.equal(strings.trim_end(" a "), " a")
	// A pair of surrogates stays together.
	testing.equal(strings.reverse("ab😀"), "😀ba")
}

texts_are_filled = () {
	testing.equal(strings.pad_start("7", 3, "0"), "007")
	testing.equal(strings.pad_end("7", 3, " "), "7  ")
	testing.equal(strings.pad_start("long", 2, "0"), "long")
	testing.equal(
		testing.panics(() { strings.pad_start("7", 3, "ab") }),
		"strings.pad_start: the filler must be one character.",
	)
	testing.equal(
		testing.panics(() { strings.pad_end("7", -1, " ") }),
		"strings.pad_end: a string cannot have -1 characters.",
	)
}

integers_are_read = () {
	testing.equal(strings.parse_int("-42"), #Some(-42))
	testing.equal(strings.parse_int("+7"), #Some(7))
	testing.equal(strings.parse_int("-9223372036854775808"), #Some(math.min_int))
	testing.each(arrays.of("", " 1", "4x", "1.0", "1,000", "9223372036854775808"), (text) {
		testing.equal(strings.parse_int(text), #None())
	})
}

numbers_are_read = () {
	testing.equal(strings.parse_float("2.5"), #Some(2.5))
	testing.equal(strings.parse_float("-1e3"), #Some(-1000.0))
	testing.equal(strings.parse_float(".5"), #Some(0.5))
	// What is outside the range of Float is no number, as for integers.
	testing.each(arrays.of("", " 1", "1,000", "NaN", "Infinity", "-Infinity", "1e999"), (text) {
		testing.equal(strings.parse_float(text), #None())
	})
}

numbers_are_written = () {
	testing.equal(strings.format(3.14159, 2), "3.14")
	testing.equal(strings.format(2.0, 0), "2")
	testing.equal(strings.format(-0.5, 3), "-0.500")
}

characters_have_kinds = () {
	testing.equal(arrays.filter(arrays.of("7", "x", "77"), strings.is_digit), arrays.of("7"))
	testing.equal(arrays.filter(arrays.of("é", "7"), strings.is_letter), arrays.of("é"))
	testing.equal(arrays.filter(arrays.of("\t", ""), strings.is_whitespace), arrays.of("\t"))
}

texts_follow_their_laws = () {
	testing.property(@schemas.of((schemas.string, schemas.string |> schemas.max_length(2))), ((text, part)) {
		testing.equal(strings.from_codes(strings.codes(text)), text)
		testing.equal(strings.concat(strings.chars(text)), text)
		index = random.int(-2, strings.length(text) + 3)
		testing.equal(strings.take(text, index) <> strings.skip(text, index), text)
		testing.equal(strings.join(strings.split(text, "a"), "a"), text)
		testing.check(
			strings.contains(text, part) == options.is_some(strings.index_of(text, part)),
			"'contains' and 'index_of' disagree on '" <> part <> "' in '" <> text <> "'.",
		)
		testing.check(
			strings.starts_with(part <> text, part),
			"'" <> part <> text <> "' does not start with '" <> part <> "'.",
		)
		testing.check(strings.ends_with(text <> part, part), "'" <> text <> part <> "' does not end with '" <> part <> "'.")
		testing.equal(strings.trim(text), strings.trim_end(strings.trim_start(text)))
		options.each(strings.index_of(text, part), (found) {
			testing.check(
				strings.starts_with(strings.skip(text, found), part),
				"'" <> part <> "' is not at " <> show(found) <> " of '" <> text <> "'.",
			)
		})
	})
}

numbers_are_read_as_they_are_shown = () {
	testing.property(schemas.int, (n) { testing.equal(strings.parse_int(show(n)), #Some(n)) })
	testing.property(schemas.float, (x) { testing.equal(strings.parse_float(show(x)), #Some(x)) })
}
