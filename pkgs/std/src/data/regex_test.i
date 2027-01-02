// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(not) = std/core,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(#None, #Some) = std/options,
	std/testing,
)

(
	a_match_has_a_place_and_groups,
	every_match_is_found,
	matches_are_replaced,
	a_text_is_split_at_matches,
	an_end_is_the_end_of_the_text,
	a_dollar_sign_can_be_a_character,
	matching_takes_time_in_proportion_to_the_text,
	a_text_is_matched_as_it_is,
	a_pattern_that_is_not_valid_panics,
	an_escaped_text_matches_itself,
	a_pattern_from_outside_is_checked,
	many_patterns_take_turns,
)

a_match_has_a_place_and_groups = () {
	found = regex.find("born 1815, died 1852", "([a-z]+) ([0-9]+)")
	testing.equal(found, #Some(regex.#Match(text = "born 1815", index = 0, groups = arrays.of("born", "1815"))))
	testing.equal(regex.find("never", "[0-9]+"), #None())
	testing.equal(arrays.filter(arrays.of("a1", "a"), (text) { regex.is_match(text, "[0-9]") }), arrays.of("a1"))
}

every_match_is_found = () {
	places = arrays.map(regex.find_all("born 1815, died 1852", "[0-9]+"), (found) { (found.index, found.text) })
	testing.equal(places, arrays.of((5, "1815"), (16, "1852")))
	testing.equal(regex.find_all("never", "[0-9]"), arrays.of())
}

matches_are_replaced = () {
	testing.equal(regex.replace("Ada Lovelace", "([A-Za-z]+) ([A-Za-z]+)", "$2, $1"), "Lovelace, Ada")
	testing.equal(regex.replace_with("a1b22", "[0-9]+", (found) { "<" <> found.text <> ">" }), "a<1>b<22>")
}

a_text_is_split_at_matches = () {
	testing.equal(regex.split("a, b,c", ",[ ]*"), arrays.of("a", "b", "c"))
	testing.equal(regex.split("abc", ","), arrays.of("abc"))
	// What a group matches is not a part.
	testing.equal(regex.split("a1b2c", "([0-9])"), arrays.of("a", "b", "c"))
}

an_end_is_the_end_of_the_text = () {
	ends = arrays.of("name", "name\n")
	testing.equal(arrays.filter(ends, (text) { regex.is_match(text, "^[a-z]+$") }), arrays.of("name"))
	testing.check(not(regex.is_match("one\ntwo", "^one$")), "'^one$' matches the first of two lines.")
	testing.check(regex.is_match("one\ntwo", "(?m)^one$"), "'(?m)^one$' does not match the first of two lines.")
	testing.check(regex.is_match("one\ntwo", "(?im)^ONE$"), "'(?im)^ONE$' does not match the first of two lines.")
}

a_dollar_sign_can_be_a_character = () {
	found = arrays.map(regex.find_all("$5 and 5$", "\\$5|5[$]"), (match) { match.text })
	testing.equal(found, arrays.of("$5", "5$"))
	testing.check(regex.is_match("]$", "^[]$]+$"), "A class of characters does not hold '$'.")
	testing.check(regex.is_match("\\", "^\\\\$"), "An escaped backslash before '$' does not match a backslash.")
}

matching_takes_time_in_proportion_to_the_text = () {
	text = strings.repeat("a", 10000) <> "!"
	testing.check(not(regex.is_match(text, "^(a+)+$")), "A text that ends with '!' is matched.")
	// A backreference needs backtracking.
	testing.check(regex.is_match("abcabc", "^(abc)\\1$"), "A backreference does not match.")
}

a_text_is_matched_as_it_is = () {
	testing.each(arrays.of("a.b", "$1", "[x]", "\\", "a b#"), (text) {
		testing.check(regex.is_match(text, "^" <> regex.escape(text) <> "$"), "'" <> text <> "' does not match itself.")
	})
	testing.check(not(regex.is_match("axb", regex.escape("a.b"))), "The escaped 'a.b' matches 'axb'.")
}

a_pattern_that_is_not_valid_panics = () {
	testing.contains(testing.panics(() { regex.is_match("a", "(a$") }), "'(a$'")
}

an_escaped_text_matches_itself = () {
	testing.property(schemas.string, (text) {
		testing.check(regex.is_match(text, "^" <> regex.escape(text) <> "$"), "'" <> text <> "' does not match itself.")
		testing.equal(strings.join(arrays.map(regex.find_all(text, "[^ ]+| +"), (found) { found.text }), ""), text)
	})
}

// Go accepts only such patterns, for the same reason: matching another one can take forever.
a_pattern_from_outside_is_checked = () {
	testing.equal(regex.check("^a+$"), "^a+$")
	testing.contains(testing.raises(() { regex.check("a(") }).message, "'a('")
	testing.equal(
		testing.raises(() { regex.check("(a)\\1") }),
		regex.#InvalidPattern(message = "Matching the pattern '(a)\\1' needs backtracking, which can take forever."),
	)
}

many_patterns_take_turns = () {
	arrays.each(arrays.range(0, 3), (_) {
		arrays.each(arrays.range(0, 200), (i) {
			testing.equal(regex.is_match(strings.repeat("x", i), "^" <> strings.repeat("x", i) <> "$"), #True())
			testing.equal(regex.is_match(strings.repeat("x", i), strings.repeat("x", i + 1)), #False())
		})
	})
	long = strings.repeat("a", 2000)
	testing.equal(regex.is_match(long, long), #True())
	testing.equal(regex.is_match(long, long <> "b"), #False())
}
