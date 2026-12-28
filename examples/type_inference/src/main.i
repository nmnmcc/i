// SPDX-License-Identifier: GPL-3.0-or-later

// Infers the types of some expressions.

(
	type_inference/errors,
	type_inference/inference,
	type_inference/substitutions,
	(#Apply, #Boolean, #Integer, #Lambda, #Let, #Name, Expression) = type_inference/syntax,
	type_inference/types,
)

// type_of returns the principal type of a closed expression, or the first type error.
type_of = (expression : Expression) -> String {
	catch(() { substitutions.live(() { substitutions.resolve(inference.infer(maps.empty(), expression)) }) })
	|> (#Ok(type)) { types.render(type, arrays.distinct(types.variables(type))) }
	 & (#Error(error : errors.TypeError)) { "error: " <> errors.describe(error) }
}

main = () {
	identity = #Lambda(name = "x", body = #Name("x"))
	// fun f g x -> f x (g x)
	s_combinator = #Lambda(name = "f", body = #Lambda(name = "g", body = #Lambda(
		name = "x",
		body = #Apply(
			function = #Apply(function = #Name("f"), argument = #Name("x")),
			argument = #Apply(function = #Name("g"), argument = #Name("x")),
		),
	)))
	// id id 1, which needs 'id' at two different types
	self_application = #Apply(
		function = #Apply(function = #Name("id"), argument = #Name("id")),
		argument = #Integer(1),
	)

	examples = arrays.of(
		("fun x -> x", identity),
		("fun x y -> x", #Lambda(name = "x", body = #Lambda(name = "y", body = #Name("x")))),
		("fun f g x -> f x (g x)", s_combinator),
		("fun f -> let g = f in g 3", #Lambda(name = "f", body = #Let(
			name  = "g",
			value = #Name("f"),
			body  = #Apply(function = #Name("g"), argument = #Integer(3)),
		))),
		("let id = fun x -> x in id id 1", #Let(name = "id", value = identity, body = self_application)),
		("(fun id -> id id 1) (fun x -> x)", #Apply(
			function = #Lambda(name = "id", body = self_application),
			argument = identity,
		)),
		("fun f -> let y = f true in f 1", #Lambda(name = "f", body = #Let(
			name  = "y",
			value = #Apply(function = #Name("f"), argument = #Boolean(#True())),
			body  = #Apply(function = #Name("f"), argument = #Integer(1)),
		))),
		("1 2", #Apply(function = #Integer(1), argument = #Integer(2))),
		("missing", #Name("missing")),
	)
	arrays.each(examples, ((source, expression)) {
		print(strings.pad_end(source, 34, " ") <> type_of(expression))
	})
}
