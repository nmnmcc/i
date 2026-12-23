// SPDX-License-Identifier: GPL-3.0-or-later

// Infers the types of some expressions.

(
	(describe) = type_inference/errors,
	(infer) = type_inference/infer,
	(#Apply, #Boolean, #Integer, #Lambda, #Let, #Name, Expression) = type_inference/syntax,
	(render, variables) = type_inference/types,
	(#Inference, resolve) = type_inference/unify,
)

// The principal type of a closed expression, or the first type error.
type_of = (expression : Expression) -> String {
	catch(() {
		initial = #Inference(next = 0, substitution = maps.empty())
		(t, _) = states.run(initial, () <- (state : #State[#Inference]) { resolve(infer(maps.empty(), expression)) })
		t
	})
	|> (#Ok(t)) { render(t, arrays.distinct(variables(t))) }
	 & (#Error(error)) { "error: " <> describe(error) }
}

main = () {
	identity = #Lambda("x", #Name("x"))
	// fun f g x -> f x (g x)
	s_combinator = #Lambda("f", #Lambda("g", #Lambda(
		"x",
		#Apply(#Apply(#Name("f"), #Name("x")), #Apply(#Name("g"), #Name("x"))),
	)))
	// id id 1, which needs 'id' at two different types
	self_application = #Apply(#Apply(#Name("id"), #Name("id")), #Integer(1))

	examples = arrays.of(
		("fun x -> x", identity),
		("fun x y -> x", #Lambda("x", #Lambda("y", #Name("x")))),
		("fun f g x -> f x (g x)", s_combinator),
		("fun f -> let g = f in g 3", #Lambda("f", #Let("g", #Name("f"), #Apply(#Name("g"), #Integer(3))))),
		("let id = fun x -> x in id id 1", #Let("id", identity, self_application)),
		("(fun id -> id id 1) (fun x -> x)", #Apply(#Lambda("id", self_application), identity)),
		("fun f -> let y = f true in f 1", #Lambda(
			"f",
			#Let("y", #Apply(#Name("f"), #Boolean(#True())), #Apply(#Name("f"), #Integer(1))),
		)),
		("1 2", #Apply(#Integer(1), #Integer(2))),
		("missing", #Name("missing")),
	)
	arrays.each(examples, (example) {
		(source, expression) = example
		print(strings.pad_end(source, 34, " ") <> type_of(expression))
	})
}
