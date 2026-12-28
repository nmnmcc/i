// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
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
	a_pattern_from_outside_is_checked,
	an_escaped_text_matches_itself,
)

a_match_has_a_place_and_groups = () {
	found = regex.find("born 1815, died 1852", "([a-z]+) ([0-9]+)")
	testing.equal(found, #Some(regex.#Match(text = "born 1815", index = 0, groups = arrays.of("born", "1815"))))
	testing.equal(regex.find("never", "[0-9]+"), #None())
	testing.equal((regex.is_match("a1", "[0-9]"), regex.is_match("a", "[0-9]")), (#True(), #False()))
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
	testing.equal(regex.is_match("name", "^[a-z]+$"), #True())
	testing.equal(regex.is_match("name\n", "^[a-z]+$"), #False())
	testing.equal(regex.is_match("one\ntwo", "^one$"), #False())
	testing.equal(regex.is_match("one\ntwo", "(?m)^one$"), #True())
	testing.equal(regex.is_match("one\ntwo", "(?im)^ONE$"), #True())
}

a_dollar_sign_can_be_a_character = () {
	testing.equal(regex.find_all("$5 and 5$", "\\$5|5[$]") |> arrays.length, 2)
	testing.equal(regex.is_match("]$", "^[]$]+$"), #True())
	testing.equal(regex.is_match("\\", "^\\\\$"), #True())
}

matching_takes_time_in_proportion_to_the_text = () {
	testing.equal(regex.is_match(strings.repeat("a", 10000) <> "!", "^(a+)+$"), #False())
	// A backreference needs backtracking.
	testing.equal(regex.is_match("abcabc", "^(abc)\\1$"), #True())
}

a_text_is_matched_as_it_is = () {
	testing.each(arrays.of("a.b", "$1", "[x]", "\\", "a b#"), (text : String) {
		testing.equal(regex.is_match(text, "^" <> regex.escape(text) <> "$"), #True())
	})
	testing.equal(regex.is_match("axb", regex.escape("a.b")), #False())
}

a_pattern_that_is_not_valid_panics = () {
	testing.equal(testing.panics(() { regex.is_match("a", "(a$") }), "Invalid pattern '(a$' at offset 3. Not enough )'s.")
}

an_escaped_text_matches_itself = () {
	testing.property(schemas.string, (text) {
		testing.check(regex.is_match(text, "^" <> regex.escape(text) <> "$"), "It is that text.")
		testing.equal(strings.join(arrays.map(regex.find_all(text, "[^ ]+| +"), (found) { found.text }), ""), text)
	})
}

// Go accepts only such patterns, for the same reason: matching another one can take forever.
a_pattern_from_outside_is_checked = () {
	testing.equal(regex.checked("^a+$"), "^a+$")
	testing.equal(
		testing.raises(() { regex.checked("a(") }),
		regex.#InvalidPattern(message = "Invalid pattern 'a(' at offset 2. Not enough )'s."),
	)
	testing.equal(
		testing.raises(() { regex.checked("(a)\\1") }),
		regex.#InvalidPattern(message = "Matching the pattern '(a)\\1' needs backtracking, which can take forever."),
	)
}
