// SPDX-License-Identifier: GPL-3.0-or-later

// Substitute type arguments for parameters in a written type. The same operation applies a
// generic type in braces [4.2] and instantiates a definition during type checking.

(
	(#Node) = compiler/syntax,
)

(
	substitute,
)

// substitute replaces free uses of 'parameters' with the corresponding 'arguments'. A hole
// leaves its parameter alone. An occurrence keeps its key and its default.
substitute = (tree : #Node, parameters : Array[String], arguments : Array[#Node]) -> #Node {
	replace = (t : #Node) -> #Node { substitute(t, parameters, arguments) }
	need = (t : #Node) -> Array[#Node] {
		item = replace(t)
		item.form
		|> ("keys" ? t.rest == "positions") { item.parts }
		 & ("named" ? t.rest == "positions" && item.name == "Never") { arrays.of() }
		 & (_) { arrays.of(item) }
	}
	value = @if(tree.form != "named", #None(), {
		arrays.find_index(parameters, (name) { name == tree.name }) |> options.flat_map((i) { arrays.get(arguments, i) })
	})
	value
	|> (#Some(item) ? item.form != "hole") {
		#Node(..item, label = tree.label, rest = tree.rest, parameter = tree.parameter, fallback = tree.fallback)
	}
	 & (_ ? arrays.is_empty(tree.parts) && arrays.is_empty(tree.arguments) && arrays.is_empty(tree.needs)) { tree }
	 & (_) {
		#Node(
			..tree,
			parts     = arrays.map(tree.parts, replace),
			arguments = arrays.map(tree.arguments, replace),
			needs     = arrays.flat_map(tree.needs, need),
		)
	 }
}
