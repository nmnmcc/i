// SPDX-License-Identifier: GPL-3.0-or-later

// Substitute type arguments for parameters in a written type. The same operation applies a
// generic type in braces [4.2] and instantiates a definition during type checking.

(
	(#Node) = compiler/syntax,
)

(
	substitute,
	children,
	numbered,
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
	value = @if(arrays.is_empty(parameters) || tree.form != "named" || tree.binding != 0, #None(), {
		arrays.find_index(parameters, (name) { name == tree.name }) |> options.flat_map((i) { arrays.get(arguments, i) })
	})
	value
	|> (#Some(item) ? item.form != "hole") {
		#Node(..item, label = tree.label, rest = tree.rest, parameter = tree.parameter, fallback = tree.fallback)
	}
	 & (_ ? arrays.is_empty(parameters) || { arrays.is_empty(tree.parts) && arrays.is_empty(tree.arguments) && arrays.is_empty(tree.needs) }) { tree }
	 & (_) {
		#Node(
			..tree,
			parts     = @if(tree.row, arrays.flat_map(tree.parts, need), arrays.map(tree.parts, replace)),
			arguments = arrays.map(tree.arguments, replace),
			needs     = arrays.flat_map(tree.needs, need),
		)
	 }
}

// children applies a change to each immediate child, including types and default values.
children = [N](tree : #Node, change : (#Node) <- (..N) -> #Node) -> #Node {
	#Node(
		..tree,
		parts      = arrays.map(tree.parts, change),
		needs      = arrays.map(tree.needs, change),
		arguments  = arrays.map(tree.arguments, change),
		annotation = options.map(tree.annotation, change),
		guard      = options.map(tree.guard, change),
		fallback   = options.map(tree.fallback, change),
	)
}

// numbered gives each occurrence its own identity. Two uses of a template can have the
// same source position and refer to different definitions.
numbered = (tree : #Node, fresh : () -> Int) -> #Node {
	id = fresh()
	#Node(..children(tree, (child) { numbered(child, fresh) }), id = id)
}
