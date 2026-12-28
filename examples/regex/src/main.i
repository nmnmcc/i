// SPDX-License-Identifier: GPL-3.0-or-later

// Matches some patterns, and searches some lines.

(
	regex/compiler,
	regex/matcher,
	regex/parser,
)

// show_matches prints which of the texts 'pattern' matches as a whole, or why the pattern is wrong.
show_matches = (pattern : String, texts : Array[String]) {
	label = strings.pad_end(pattern, 16, " ")
	catch(() { compiler.compile(pattern) })
	|> (#Ok(program)) {
		(matching, others) = arrays.partition(texts, (text) { matcher.matches(program, text) })
		print(label <> " matches " <> show(matching) <> ", not " <> show(others))
	}
	 & (#Error(error : parser.ParseError)) { print(label <> " error: " <> parser.describe(error)) }
}

// grep prints the lines that contain a match.
grep = (pattern : String, lines : Array[String]) {
	program = compiler.compile(".*(" <> pattern <> ").*")
	print("Lines that contain " <> pattern <> ":")
	arrays.each(arrays.filter(lines, (line) { matcher.matches(program, line) }), (line) { print("  " <> line) })
}

main = () {
	show_matches("a(b|c)*d", arrays.of("ad", "abcbd", "abce"))
	show_matches("colou?r", arrays.of("color", "colour", "colouur"))
	show_matches("(ab)+", arrays.of("abab", "aba", ""))
	show_matches("[a-z]+@[a-z]+", arrays.of("ada@host", "Ada@host", "ada@"))
	show_matches("[^0-9]+", arrays.of("abc", "a1c"))
	show_matches("[0-9]+\\.[0-9]+", arrays.of("3.14", "3x14", ".5"))
	show_matches("(ab", arrays.of())
	show_matches("ab)", arrays.of())
	show_matches("[ab", arrays.of())
	show_matches("*a", arrays.of())

	// A backtracking engine tries about 2^30 ways to match this. This one follows them all in one pass over the text.
	text = strings.repeat("a", 30)
	hard = or_panic(() { compiler.compile(strings.repeat("a?", 30) <> text) })
	print("30 times 'a?' and then 30 times 'a' matches 30 times 'a': " <> show(matcher.matches(hard, text)))

	// These patterns are part of the program, so a mistake in one of them stops it.
	or_panic(() {
		grep("(disk|net) (error|timeout)", arrays.of(
			"boot: disk 1 ready",
			"net timeout after 30 s",
			"cpu: warning, 90 C",
			"disk error at block 4096",
			"net: link up",
		))
	})
}
