// SPDX-License-Identifier: GPL-3.0-or-later

// Type tests borrow their argument [4.8]. A forward declaration closes
// recursive aliases, even when substitution made a new copy of the same type.

(
	(#Bindings, binding) = compiler/bindings,
	(literal) = compiler/emit/literals,
	(plan, shape) = compiler/emit/shapes,
	(#Generator, fields, fresh) = compiler/emit/storage,
	(#Fault, fail) = compiler/faults,
	(mentions) = compiler/parameters,
	(#Node, part) = compiler/syntax,
	(equal, expand, structure) = compiler/types,
)

(
	test,
)

record = (t : #Node) <- (_ : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> (String, String) {
	l = fields(t)
	place = plan(0, l)
	n = arrays.length(l.items)
	head = "I fields[" <> show(n + 1) <> "]={0};\nif(!i_take(&" <> place <> ",x,fields))return false;\nbool ok=true"
	checks = arrays.map_indexed(l.items, (i, item) {
		check = test(item)
		value = "fields[" <> show(i) <> "]"
		@if(item.rest == "single", "&&" <> check <> "(" <> value <> ")", "&&i_every(" <> value <> "," <> check <> ")")
	})
	(head <> strings.concat(checks) <> ";\ni_clear(fields," <> show(n) <> ");\n", "ok")
}

nominal = (t : #Node) <- (_ : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> String {
	target = binding(t.binding).target
	def = part(target, 0)
	l = fields(def)
	has = "i_has(x," <> shape(t.binding, l) <> ")"
	// The constructor guarantees the fixed fields. Inspect only those
	// that can be narrowed by a type argument.
	@if(arrays.is_empty(t.arguments), has, {
		given = fields(structure(t))
		checks = arrays.map_indexed(l.items, (i, item) {
			@if(mentions(item, def.parameters) || mentions(item, target.parameters), {
				"&&" <> test(arrays.at(given.items, i)) <> "(I_FIELD(x," <> show(i) <> "))"
			}, "")
		})
		has <> strings.concat(checks)
	})
}

named = (t : #Node) <- (_ : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> String {
	t.name
	|> ("Int") { "i_is_small(x)||i_is(x,I_INTEGER)" }
	 & ("Float") { "i_is(x,I_FLOAT)" }
	 & ("String") { "i_is(x,I_STRING)" }
	 & ("Handle") { "i_is(x,I_HOST)" }
	 & ("Bytes") { "i_is(x,I_BYTES)" }
	 & ("Array") { "i_is(x,I_ARRAY)&&i_every(x," <> test(arrays.at(t.arguments, 0)) <> ")" }
	 & ("Data") { "i_is_data(x)" }
	 & ("Never") { "false" }
	 & (_ ? t.binding == 0) { "true" }
	 & (_ ? binding(t.binding).constructor != 0) { nominal(t) }
	 & (_) { test(expand(t)) <> "(x)" }
}

body = (t : #Node) <- (_ : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> (String, String) {
	t.form
	|> ("literal") { ("", "i_matches(x," <> literal(t) <> ")") }
	 & ("arrow") { ("", "i_is(x,I_FUNCTION)") }
	 & (_ : "choice" | "both" | "except") {
		left = test(part(t, 0))
		right = test(part(t, 1))
		op = t.form |> ("choice") { "||" } & ("both") { "&&" } & (_) { "&&!" }
		("", left <> "(x)" <> op <> right <> "(x)")
	 }
	 & ("keys") { record(t) }
	 & ("named") { ("", named(t)) }
	 & (_) { fail("4.8", t.token.at, "This type cannot be tested at run time.") }
}

// test returns the name of the predicate for this occurrence or instantiation.
test = (t : #Node) <- (g : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> String {
	@if(t.form == "hole", "i_any", {
		same = (pair : (#Node, String)) { equal(t, pair.0) }
		existing = @if(t.form == "named", lists.find(g.predicates.get(), same), options.filter(g.tests.find(t.id), same))
		existing
		|> (#Some((_, id))) { id }
		 & (#None()) {
			id = fresh("test")
			@if(t.form == "named", g.predicates.put(#Cons((t, id), g.predicates.get())), {
				@if(t.id == 0, (), g.tests.put(t.id, (t, id)))
			})
			g.declarations.add("static bool " <> id <> "(I);\n")
			(code, result) = body(t)
			g.bodies.add("static bool " <> id <> "(I x){\n" <> code <> "return " <> result <> ";\n}\n")
			id
		 }
	})
}
