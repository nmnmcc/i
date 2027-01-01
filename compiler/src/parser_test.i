// SPDX-License-Identifier: GPL-3.0-or-later

// Pin the tree shape as well as the errors. A parser used by the macro service can read
// a single expression or binding without the restrictions on a file or a block.

(
	(#Place) = compiler/core,
	compiler/parser,
	(#Node, part) = compiler/syntax,
)

(
	module_header,
	precedence,
	branches,
	patterns_and_defaults,
	generic_type,
	quoted_input,
	fragments,
	integer_bounds,
	invalid_syntax,
	depth,
)

first = (text : String) -> #Node { part(parser.statements(2, text), 0) }

module_header = () {
	source = "(alias = (add, #T) = tools/math, pkg/lib)\n(#T(..), f)\nf = 1"
	file = parser.parse(4, source)
	imported = arrays.at(file.imports, 0)
	testing.equal(imported.path, "tools/math")
	testing.equal(imported.alias, #Some("alias"))
	testing.equal(imported.at, #Place(file = 4, line = 1, column = 2))
	testing.equal(arrays.map(imported.names, (pair) { pair.1 }), arrays.of("add", "#T"))
	testing.equal(arrays.at(file.imports, 1).alias, #None())
	testing.equal(arrays.map(file.exports, (item) { item.constructor }), arrays.of(#True(), #False()))
	testing.equal(part(file.body, 0).form, "bind")
}

precedence = () {
	call = first("-x + 3 * y |> map[Int](label = 1) |> finish")
	testing.equal(part(call, 0).name, "finish")
	map = part(part(call, 1), 0)
	testing.equal(arrays.at(part(map, 0).arguments, 0).name, "Int")
	items = part(map, 1)
	testing.equal(part(items, 1).label, "label")
	sum = part(items, 0)
	testing.equal(sum.name, "+")
	testing.equal(part(sum, 0).name, "negate")
	testing.equal(part(sum, 1).name, "*")
}

branches = () {
	fn = first("[A](x : A ? ok(x)) <- (clock : #Clock) -> A { x } & (0) { 1 }")
	testing.equal(fn.parameters, arrays.of("A"))
	testing.equal(arrays.length(fn.parts), 2)
	branch = part(fn, 0)
	testing.equal(options.or_panic(part(branch, 0).guard).form, "call")
	testing.equal(arrays.at(branch.needs, 0).name, "clock")
	testing.equal(options.or_panic(branch.annotation).name, "A")
	testing.equal(part(part(branch, 1), 0).name, "x")
}

patterns_and_defaults = () {
	binding = first("data.#T(first, ..more, x = n : Int = 3, .. = rest) = value")
	keys = part(binding, 0)
	testing.equal(keys.name, "data.#T")
	testing.equal(arrays.map(keys.parts, (item) { item.rest }), arrays.of("single", "positions", "single", "labels"))
	x = part(keys, 2)
	testing.equal(x.label, "x")
	testing.equal(options.or_panic(x.annotation).name, "Int")
	testing.equal(options.or_panic(x.fallback).name, "3")
}

generic_type = () {
	definition = first("F = { [A, N] (x : A = _, y = A) <- (..N) -> A }[Int, (#One, #Two)]")
	fn = part(definition, 0)
	input = part(fn, 0)
	testing.equal(part(input, 0).parameter, "x")
	testing.equal(options.is_some(part(input, 0).fallback), #True())
	testing.equal(part(input, 1).label, "y")
	testing.equal(part(input, 1).name, "Int")
	testing.equal(part(fn, 1).name, "Int")
	testing.equal(arrays.map(fn.needs, (t) { t.name }), arrays.of("#One", "#Two"))
}

quoted_input = () {
	macro = first("@source.body[_, Int](`(~name, ~value))")
	testing.equal(macro.name, "source.body")
	testing.equal(arrays.at(macro.arguments, 0).form, "hole")
	quote = part(part(macro, 0), 0)
	testing.equal(quote.form, "quote")
	testing.equal(part(part(quote, 0), 0).form, "insert")
}

fragments = () {
	tree = parser.statements(2, ";;f(x);;; y = 5;")
	testing.equal(arrays.map(tree.parts, (item) { item.form }), arrays.of("call", "bind"))
	testing.equal(catch(() { parser.parse(2, "f(x)") }) |> (#Error(f)) { f.rule } & (_) { "" }, "3.12")
}

rejected = (input : String, rule : String, column : Int) {
	catch(() { first(input) })
	|> (#Error(fault)) {
		testing.equal(fault.rule, rule)
		testing.equal(fault.at, #Some(#Place(file = 2, line = 1, column = column)))
	}
	 & (#Ok(_)) { panic(input) }
}

integer_bounds = () {
	testing.equal(first("-9223372036854775808").name, "-9223372036854775808")
	testing.equal(first("-000").name, "0")
	rejected("-9223372036854775809", "3.2", 2)
	rejected("9223372036854775808", "3.2", 1)
}

invalid_syntax = () {
	rejected("1 < 2 == 3", "3.5", 7)
	rejected("f(x = 1, x = 2)", "3.8", 10)
	rejected("(..xs, y) = x", "3.8", 8)
	rejected("T = [A, A] A", "4.2", 9)
	rejected("T = { [A] A }[_]", "4.2", 5)
	rejected("f = () { x = 3 }", "3.12", 8)
	rejected("a = b c", "3.4", 7)
}

depth = () {
	source = strings.repeat("(", 200) <> "x" <> strings.repeat(")", 200)
	rejected(source, "3.5", 171)
}
