// SPDX-License-Identifier: GPL-3.0-or-later

// Types, and type schemes for what let binds.

(
	#IntType(..),
	#BoolType(..),
	#Variable(..),
	#Arrow(..),
	Type,
	#Scheme(..),
	Environment,
	variables,
	free,
	render,
	render_together,
)

#IntType = ()
#BoolType = ()
#Variable = (Int)
#Arrow = (Type, Type) // parameter and result
Type = #IntType | #BoolType | #Variable | #Arrow

// A type that is generic in some of its variables, such as the type of a 'let'-bound function.
#Scheme = (generic = #Set[Int], body = Type)
Environment = #Map[String, #Scheme]

// The variables of a type, from left to right.
variables : (Type) -> Array[Int] =
	  (#Variable(v)) { arrays.of(v) }
	& (#Arrow(parameter, result)) { arrays.append(variables(parameter), variables(result)) }
	& (_) { arrays.of() }

free = (t : Type) { sets.from_array(variables(t)) }

// Variables are named 'a', 'b', and so on, by their position in 'order'.
render = (t : Type, order : Array[Int]) -> String {
	t
	|> (#IntType()) { "Int" }
	 & (#BoolType()) { "Bool" }
	 & (#Variable(v)) {
		position = options.or_panic(arrays.find_index(order, (w) { w == v }))
		strings.at("abcdefghijklmnopqrstuvwxyz", position)
	 }
	 & (#Arrow(parameter, result)) {
		left = parameter
			|> (#Arrow(_, _)) { "(" <> render(parameter, order) <> ")" }
			 & (_) { render(parameter, order) }
		left <> " -> " <> render(result, order)
	 }
}

// Renders types that belong together, so that a variable has the same name in each of them.
render_together = (types : Array[Type]) -> Array[String] {
	order = arrays.distinct(arrays.flat_map(types, variables))
	arrays.map(types, (t) { render(t, order) })
}
