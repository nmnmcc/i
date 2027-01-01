// SPDX-License-Identifier: GPL-3.0-or-later

// The declaration pass has no dependency on C symbol lookup, the linker, or type inference.

(
	(#Bindings, binding, create, defined, globals) = compiler/bindings,
	compiler/declarations,
	compiler/parser,
	(#Node, part) = compiler/syntax,
	(numbered) = compiler/syntax/changes,
)

(
	distinct_identities,
	shadowing,
	closed_parameters,
	external_functions,
	rejected_declarations,
)

declare = (text : String) <- (defs : #Bindings) {
	body = numbered(parser.statements(1, text), defs.fresh)
	declarations.block(bindings.empty(), body)
}

distinct_identities = () {
	run = () <- (_ : #Bindings) {
		(scope, body, _) = declare("A = Int\n#B = ()\n(x, y) = (1, 2)\nf = () { x }")
		names = defined(scope)
		testing.equal(arrays.map(names, (id) { binding(id).target.name }), arrays.of("A", "#B", "x", "y", "f"))
		testing.equal(globals(), arrays.skip(names, 1))
		testing.equal(arrays.map(globals(), (id) { binding(id).global }), arrays.of(1, 2, 3, 4))
		testing.equal(arrays.map(globals(), (id) { binding(id).constructor }), arrays.of(1, 0, 0, 0))
		testing.equal(binding(arrays.at(names, 2)).statement, part(body, 2).id)
		testing.equal(binding(arrays.at(names, 3)).statement, part(body, 2).id)
		testing.equal(part(part(body, 3), 1).binding, arrays.at(names, 4))
	}
	run() <- (create())
}

shadowing = () {
	run = () <- (defs : #Bindings) {
		(outer, _, _) = declare("a = 1\nb = 2")
		body = numbered(parser.statements(1, "a = 3"), defs.fresh)
		(inner, _, _) = declarations.block(bindings.nested(outer, 12), body)
		testing.equal(bindings.lookup(inner, "a") == bindings.lookup(outer, "a"), #False())
		testing.equal(bindings.lookup(inner, "b"), bindings.lookup(outer, "b"))
		testing.equal(binding(bindings.lookup(inner, "a")).owner, 12)
		testing.equal(arrays.length(globals()), 2)
	}
	run() <- (create())
}

closed_parameters = () {
	run = () <- (defs : #Bindings) {
		scope = bindings.parameters(bindings.nested(bindings.empty(), 9), arrays.of("A", "B"))
		body = numbered(parser.statements(1, "#Box = [A](x = A, y = B)"), defs.fresh)
		(inner, _, _) = declarations.block(scope, body)
		type = binding(bindings.lookup(inner, "#Box")).target
		testing.equal(type.parameters, arrays.of("B"))
		testing.equal(part(type, 0).parameters, arrays.of("A"))
	}
	run() <- (create())
}

external_functions = () {
	run = () <- (_ : #Bindings) {
		code = "f : (Int) -> Int = @extern(\"f_\\u{35}\", \"lib.a\", \"lib.a\")\n"
			<> "g : () -> () = @extern(\"go\", \"lib.a\", \"lib-2\", pure = #True())\n"
			<> "h : () <- (#Foreign) -> () = @extern(\"h\", pure = #True())"
		(_, body, libraries) = declare(code)
		testing.equal(libraries, arrays.of("lib.a", "lib-2"))
		testing.equal(part(part(body, 0), 1).form, "foreign")
		testing.equal(part(part(body, 0), 1).name, "f_5")
		needs = (s : #Node) { arrays.map(options.or_panic(part(s, 0).annotation).needs, (t) { t.name }) }
		testing.equal(arrays.map(body.parts, needs), arrays.of(arrays.of("#Foreign"), arrays.of(), arrays.of("#Foreign")))
	}
	run() <- (create())
}

rejected_declarations = () {
	reject = (text : String, rule : String) {
		catch(() { declare(text) <- (create()) })
		|> (#Error(fault)) { testing.equal(fault.rule, rule) }
		 & (#Ok(_)) { panic(text) }
	}
	reject("x = 1\nx = 2", "3.10")
	reject("#Word = Int", "4.2")
	reject("f = @extern(\"f\")", "6.1")
	reject("f : Int = @extern(\"f\")", "6.1")
	reject("f : () -> Int = @extern(\"a\\u{0}b\")", "6.1")
	reject("f : () -> Int = @extern(\"ok\", \"-flag\")", "6.1")
	reject("f : () -> Int = @extern(\"ok\", pure = yes)", "6.1")
}
