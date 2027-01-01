// SPDX-License-Identifier: GPL-3.0-or-later

// The input and output streams carry the original string tokens, and
// positions count decoded UTF-16 units within the arguments of the call.

(
	(#Place) = compiler/core,
	compiler/expansion/positions,
	compiler/expansion/stream,
	compiler/expansion/trees,
	compiler/parser,
	(#Node, part) = compiler/syntax,
)

(
	coordinates,
	multiple_arguments,
	invalid_trees,
	hygiene,
)

invocation = () -> #Node {
	text = "v = @read(\"x\\u{1F642}\\ny\", 42, \"🦊z\")"
	part(part(parser.parse(5, text).body, 0), 1)
}

coordinates = () {
	call = invocation()
	origin = call.token.at
	first = part(part(call, 0), 0).token.at
	last = part(part(call, 0), 2).token.at
	at = positions.locator(call)
	index = (row : Int, column : Int) { at(origin, row, column).column }
	testing.equal(at(first, -1, 1), first)
	testing.equal(at(first, 0, 1), origin)
	testing.equal(at(first, 3, 1), origin)
	testing.equal(index(1, 2), first.column + 2)
	testing.equal(index(1, 3), first.column + 2)
	testing.equal(index(2, 1), first.column + 13)
	testing.equal(index(4, 1), last.column + 1)
	testing.equal(index(4, 2), last.column + 1)
	testing.equal(index(4, 3), last.column + 3)
	testing.equal(at(first, 4, 5), origin)
}

entry = (name : String, text : String, header : String = "-1 0 0") -> String {
	header <> "\n" <> show(name) <> "\n" <> show(text) <> "\n"
}

multiple_arguments = () {
	value = "\u{0}\u{d800}a\n"
	args = stream.arguments(entry("String", value) <> entry("Error", "message"))
	testing.equal(arrays.map(args, (s) { s.text }), arrays.of(value, "message"))
	call = invocation()
	t = stream.read(entry("Quote", "", "1 1 1") <> entry("Int", "7") <> "\n// 01", call)
	testing.equal(t.at, arrays.at(t.children, 0).at)
	testing.equal(t.at, #Some(#Place(file = 5, line = 1, column = 12)))
}

invalid_trees = () {
	call = invocation()
	reject = (text : String) {
		catch(() { trees.result(stream.read(text, call), call.token, 1, #False()) })
		|> (#Error(fault)) { fault.rule }
		 & (#Ok(_)) { panic("Accepted malformed syntax.") }
	}
	testing.equal(reject(entry("Error", "I0310: Undefined.")), "3.10")
	testing.equal(reject(entry("Error", "Unknown.")), "7.1")
	testing.equal(reject(entry("Quote", "")), "7.1")
	testing.equal(reject(entry("Var", "bad+name")), "7.1")
	testing.equal(reject(entry("Int", "1x")), "7.1")
	testing.equal(reject(entry("Float", "1e900")), "7.1")
	testing.equal(reject(entry("Int", "1") <> "more"), "7.1")
	testing.equal(reject(entry("Set", "", "-1 0 2147483647")), "7.1")
}

hygiene = () {
	call = invocation()
	value = stream.read(entry("Var", "x#?"), call)
	testing.equal(trees.result(value, call.token, 3, #False()).name, "x#3")
	testing.equal(trees.result(value, call.token, 4, #False()).name, "x#4")
}
