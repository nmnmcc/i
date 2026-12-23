// SPDX-License-Identifier: GPL-3.0-or-later

// Matches some patterns, and searches some lines.

(
	(regex) = regex/compiler,
	(matches) = regex/matcher,
)

// Prints which of the texts a pattern matches as a whole, or why the pattern is wrong.
show_matches = (pattern : String, texts : Array(String)) {
	label = strings.pad_end(pattern, 16, " ")
	catch(() { regex(pattern) })
	|> (#Ok(program)) {
		(yes, no) = arrays.partition(texts, (text) { matches(program, text) })
		print(label <> " matches " <> show(yes) <> ", not " <> show(no))
	}
	& (#Error(message)) { print(label <> " error: " <> message) }
}

// Prints the lines that contain a match.
grep = (pattern : String, lines : Array(String)) {
	program = regex(".*(" <> pattern <> ").*")
	print("Lines that contain " <> pattern <> ":")
	arrays.each(arrays.filter(lines, (line) { matches(program, line) }), (line) { print("  " <> line) })
}

main = () {
	show_matches("a(b|c)*d", ["ad", "abcbd", "abce"])
	show_matches("colou?r", ["color", "colour", "colouur"])
	show_matches("(ab)+", ["abab", "aba", ""])
	show_matches("[a-z]+@[a-z]+", ["ada@host", "Ada@host", "ada@"])
	show_matches("[^0-9]+", ["abc", "a1c"])
	show_matches("[0-9]+\\.[0-9]+", ["3.14", "3x14", ".5"])
	show_matches("(ab", [])
	show_matches("ab)", [])
	show_matches("[ab", [])
	show_matches("*a", [])

	// A backtracking engine tries about 2^30 ways to match this. This one follows them all in one pass over the text.
	text = strings.repeat("a", 30)
	hard = results.get(catch(() { regex(strings.repeat("a?", 30) <> text) }))
	print("30 times 'a?' and then 30 times 'a' matches 30 times 'a': " <> show(matches(hard, text)))

	// These patterns are part of the program, so a mistake in one of them stops it.
	results.get(catch(() {
		grep("(disk|net) (error|timeout)", [
			"boot: disk 1 ready",
			"net timeout after 30 s",
			"cpu: warning, 90 C",
			"disk error at block 4096",
			"net: link up"
		])
	}))
}
