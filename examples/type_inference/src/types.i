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
	free_variables,
	render,
	render_together,
)

#IntType = ()
#BoolType = ()
#Variable = (Int)

// #Arrow is the type of a function, from the type of its parameter to that of its result.
#Arrow = (parameter = Type, result = Type)

// Type is a type of the calculus. A variable stands for a type that is not known yet, by its number.
Type = #IntType | #BoolType | #Variable | #Arrow

// A #Scheme is a type that is generic in some of its variables, such as the type of a function that 'let' binds.
#Scheme = (generic = #Set[Int], body = Type)

// Environment is the type scheme of each name that is in scope.
Environment = #Map[String, #Scheme]

// variables returns the variables of a type, from left to right, each as often as it appears.
variables : (Type) -> Array[Int] =
	  (#Variable(variable)) { arrays.of(variable) }
	& (#Arrow(parameter, result)) { arrays.append(variables(parameter), variables(result)) }
	& (_ : #IntType | #BoolType) { arrays.of() }

// free_variables returns the variables of a type.
free_variables = (type : Type) -> #Set[Int] { sets.from_array(variables(type)) }

// render returns a type as it is written, such as "(a -> b) -> a". A variable is a letter, by its position in 'order',
// which holds every variable of the type and at most 26.
render = (type : Type, order : Array[Int]) -> String {
	type
	|> (#IntType()) { "Int" }
	 & (#BoolType()) { "Bool" }
	 & (#Variable(variable)) {
		position = options.or_panic(arrays.find_index(order, (other) { other == variable }))
		strings.at("abcdefghijklmnopqrstuvwxyz", position)
	 }
	 & (#Arrow(parameter, result)) {
		parameter_text = parameter
			|> (_ : #Arrow) { "(" <> render(parameter, order) <> ")" }
			 & (_) { render(parameter, order) }
		parameter_text <> " -> " <> render(result, order)
	 }
}

// render_together returns types that belong together as they are written, so that a variable has the same letter in
// each of them.
render_together = (types : Array[Type]) -> Array[String] {
	order = arrays.distinct(arrays.flat_map(types, variables))
	arrays.map(types, (type) { render(type, order) })
}
