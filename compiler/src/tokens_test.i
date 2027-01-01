// SPDX-License-Identifier: GPL-3.0-or-later

// The same input should work when it comes from a file, the editor, or a macro.

(
	(#Place) = compiler/core,
	compiler/literals,
	compiler/source,
	compiler/tokens,
)

(
	brackets_and_positions,
	separators_follow_the_innermost_brackets,
	comments_and_explicit_separators,
	names_and_numbers,
	escaped_strings,
	source_bytes,
	bad_input,
	unfinished_input,
	long_input,
)

brackets_and_positions = () {
	source = "\u{feff}a = (\"🙂\", [T](x : T) { x })\r\nb = a.0"
	items = tokens.scan(7, source)
	testing.equal(arrays.at(items, 2).close, 16)
	testing.equal(arrays.at(items, 4).at, #Place(file = 7, line = 1, column = 10))
	testing.equal(arrays.at(items, 5).close, 7)
	testing.equal(arrays.at(items, 8).close, 12)
	testing.equal(arrays.at(items, 17).text, ";")
	testing.equal(arrays.at(items, 18).at, #Place(file = 7, line = 2, column = 1))
}

separators_follow_the_innermost_brackets = () {
	items = tokens.scan(0, "f(\na,\n{ b\nc\n}\n)\n@macro()\nx\n+ y")
	testing.equal(
		arrays.map(items, (item) { item.text }),
		arrays.of("f", "(", "a", ",", "{", "b", ";", "c", "}", ")", ";", "@", "macro", "(", ")", ";", "x", "+", "y", ""),
	)
}

comments_and_explicit_separators = () {
	text = "a; // test \t\r\nb\nc"
	items = tokens.written(0, text)
	testing.equal(arrays.map(items, (item) { item.text }), arrays.of("a", ";", "// test", "b", "c", ""))
	testing.equal(arrays.at(items, 2).kind, "comment")
	testing.equal(arrays.map(tokens.scan(0, text), (item) { item.text }), arrays.of("a", ";", "b", ";", "c", ""))
}

names_and_numbers = () {
	items = tokens.scan(0, "_ _temp x_1 #Type T2 1.5e-3 42 t.1.2")
	testing.equal(
		arrays.map(items, (item) { item.kind }),
		arrays.of("ignored", "ignored", "name", "type", "type", "float", "int", "name", "symbol", "int", "symbol", "int", "end"),
	)
}

escaped_strings = () {
	at = #Place(file = 0, line = 1, column = 1)
	text = "\"\\n\\t\\r\\\\\\\"\\u{0}\\u{d800}\\u{1F600}\""
	testing.equal(literals.unescape(text, at), "\n\t\r\\\"\u{0}\u{d800}😀")
	testing.equal(arrays.at(tokens.scan(0, text), 0).text, text)
}

source_bytes = () {
	sample = "x = \"\u{fffd}\""
	testing.equal(source.decode(0, encoding.to_utf8(sample)), sample)
	prefix = encoding.to_utf8("\u{feff}// π\r\n// 🙂 ")
	data = bytes.concat(arrays.of(prefix, bytes.from_array(arrays.of(239, 191))))
	catch(() { source.decode(7, data) })
	|> (#Error(fault)) {
		testing.equal(fault.rule, "3.1")
		testing.equal(fault.at, #Some(#Place(file = 7, line = 2, column = 7)))
	}
	 & (#Ok(_)) { panic("Expected a decoding error.") }
}

bad_input = () {
	check = (text : String, rule : String, column : Int) {
		catch(() { tokens.scan(0, text) })
		|> (#Error(fault)) {
			testing.equal(fault.rule, rule)
			testing.equal(fault.at, #Some(#Place(file = 0, line = 1, column = column)))
		}
		 & (#Ok(_)) { panic(text) }
	}
	check(" #a", "3.2", 2)
	check("_Name", "3.2", 1)
	check("x = 1.2e-", "3.2", 5)
	check("x = 1.2e9999", "3.2", 5)
	check("x = \"\\u{110000}\"", "3.3", 5)
	check("x = \"\\q\"", "3.3", 5)
	check("\"unfinished", "3.3", 1)
	check("([)]", "3.5", 3)
	check("([", "3.5", 2)
}

unfinished_input = () {
	items = tokens.partial(0, "f( [#) ] {")
	testing.equal(arrays.at(items, 1).close, 4)
	testing.equal(arrays.at(items, 2).close, 4)
	testing.equal(arrays.at(items, 6).close, 7)
}

long_input = () {
	text = strings.repeat("a", 70000)
	items = tokens.scan(1, text <> " = \"" <> text <> "\"")
	testing.equal(arrays.length(items), 4)
	testing.equal(arrays.at(items, 3).at.column, 140006)
}
