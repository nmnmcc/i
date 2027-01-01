// SPDX-License-Identifier: GPL-3.0-or-later

// Test the order of resolution before a native evaluator runs. A small evaluator supplies
// trees, letting each test inspect the arguments and the names of generated definitions.

(
	compiler/analysis,
	(#Bindings, binding, create, lookup) = compiler/bindings,
	compiler/faults,
	compiler/groups,
	(Evaluate) = compiler/invocations,
	compiler/modules,
	compiler/packages,
	compiler/parser,
	compiler/resolution,
	(#Node, part) = compiler/syntax,
	compiler/tables,
	compiler/typing,
	std/system/commands,
)

(
	recursive_functions,
	recursive_types,
	generated_definitions,
	delayed_calls,
	compile_time_visibility,
	template_names,
	position_names,
	overload_choices,
	dependent_errors,
)

unexpected : Evaluate = ((_, x, _)) { panic("Unexpected invocation of " <> x.name) }

program = (text : String, run : Evaluate = unexpected, check : Option[typing.#Typing] = #None()) -> (#Bindings, Array[faults.#Fault]) {
	defs = create()
	input = arrays.of[(String, files.Contents)](
		("compiler/foundation.i", "#Syntax = ()\n#True = ()"),
		("pkgs/std/src/host.i", "(std/collections/arrays)\n(run)\nrun = (f : () -> ()) { arrays.of()\nf() }"),
		("pkgs/std/src/prelude.i", "((of) = std/collections/arrays)"),
		("pkgs/std/src/collections/arrays.i", "(of)\nof = () { () }"),
		("app/i.toml", "name = \"app\""),
		("app/src/main.i", text),
	)
	unused = (_ : commands.#Command, _ : String) -> commands.#Finished { panic("Unexpected command.") }
	result = files.memory(input, () {
		layout = commands.fixed(unused, () { packages.open("app", "pkgs") })
		modules.run(layout, () {
			(_, errors) = faults.run(() {
				check
				|> (#None()) {
					modules.load("app", #False())
					faults.attempt(() { resolution.resolve(run) <- (defs) }, () { () })
				}
				 & (#Some(pass)) {
					faults.attempt(() { analysis.analyze("app", #False(), #False(), run) <- (defs, pass) }, () { () })
				 }
			})
			errors
		})
	})
	(defs, result.value)
}

checked = (text : String, run : Evaluate = unexpected) {
	(defs, errors) = program(text, run)
	testing.equal(errors, arrays.of())
	unit = options.or_panic(arrays.find(maps.values(defs.units.read()), (item) {
		maps.contains_key(item.scope.names, "main")
	}))
	(defs, unit)
}

recursive_functions = () {
	code = "f = () { g() }\ng = () { f() }\nh : () -> Int = () { i() }\ni = () { h() }\nmain = () { main() }"
	(defs, unit) = checked(code)
	groups.functions(unit.body) <- (defs)
	id = (name : String) { lookup(unit.scope, name) }
	testing.equal(defs.groups.get(id("f")), arrays.of(id("g"), id("f")))
	testing.equal(defs.groups.get(id("main")), arrays.of(id("main")))
	testing.equal(defs.groups.has(id("h")), #False())
	testing.equal(defs.groups.has(id("i")), #False())
}

recursive_types = () {
	(_, errors) = program("A = [T](B[Array[T]])\nB = [T](A[T])")
	testing.equal(arrays.map(errors, (e) { e.rule }), arrays.of("4.2"))
}

generated_definitions = () {
	calls = tables.cell(arrays.of[(String, Bool)]())
	run : Evaluate = ((m, x, definitions)) {
		calls.put(arrays.append(calls.get(), arrays.of((x.name, definitions))))
		catch(() { parser.statements(m.id, "a = b\nb = 2\nf : () -> Int = @extern(\"read_it\", \"example\", pure = #True())") })
	}
	(defs, unit) = checked("make = () { () }\n@make()\nmain = () { a }", run)
	testing.equal(calls.get(), arrays.of(("make", #True())))
	testing.equal(unit.libraries, arrays.of("example"))
	testing.equal(arrays.length(unit.body.parts), 5)
	a = binding(lookup(unit.scope, "a")) <- (defs)
	testing.equal(options.or_panic(a.value).binding, lookup(unit.scope, "b"))
}

delayed_calls = () {
	seen = tables.cell(arrays.of[(String, Bool)]())
	run : Evaluate = ((m, x, definitions)) {
		seen.put(arrays.append(seen.get(), arrays.of((x.name, definitions))))
		catch(() { part(parser.statements(m.id, "17"), 0) })
	}
	(defs, unit) = checked("main = () { @one() }\none = () { @two() }\ntwo = () { 2 }", run)
	testing.equal(seen.get(), arrays.of(("two", #False()), ("one", #False())))
	fn = options.or_panic(defs.definitions.get(lookup(unit.scope, "one")).value)
	testing.equal(part(part(part(fn, 0), 1), 0).token.text, "17")
}

compile_time_visibility = () {
	reject = (text : String, message : String) {
		(_, errors) = program(text)
		testing.equal(arrays.map(errors, (e) { (e.rule, e.message) }), arrays.of(("7.1", message)))
	}
	reject("f = (x) { x }\ng = (local) { @f(local) }", "The local name 'local' has no value at compile time.")
	reject("@f()\nf = () { () }", "'f' is defined after the compile-time call.")
	reject("f = () { @f() }", "The compile-time call depends on itself.")
}

template_names = () {
	(defs, unit) = checked("a = 1\nmain = (x) { `{ a + ~x } }")
	fn = options.or_panic(defs.definitions.get(lookup(unit.scope, "main")).value)
	branch = part(fn, 0)
	value = part(part(branch, 1), 0)
	testing.equal(value.form, "frozen")
	testing.equal(arrays.at(value.needs, 0).binding, part(part(branch, 0), 0).id)
	mentions = (x : #Node) -> Bool {
		{ x.form == "literal" && x.token.text == "\"a~app/main\"" } || arrays.exists(x.parts, mentions)
	}
	testing.equal(mentions(part(value, 0)), #True())
}

position_names = () {
	names = (text : String) { typing.position_names(part(parser.statements(0, text), 0)) }
	testing.equal(names("(_first, 0) { 1 } & (first, last) { 2 }"), arrays.of("first", "last"))
	testing.equal(names("(a, b) { 1 } & (a, c) { 2 }"), arrays.of("a", ""))
	testing.equal(names("(a, 0) { 1 } & (0, a) { 2 }"), arrays.of("", ""))
}

overload_choices = () {
	pass = typing.create()
	(defs, errors) = program("(twice)\ntwice : (Int) -> Int & (Float) -> Float = (x) { x + x }", check = #Some(pass))
	testing.equal(errors, arrays.of())
	f = options.or_panic(arrays.find(maps.values(defs.definitions.read()), (b) { b.target.name == "twice" }))
	branches = pass.branches.get(options.or_panic(f.value).id)
	choices = arrays.map(branches, (branch) {
		x = part(part(branch, 0), 0)
		plus = part(part(branch, 1), 0)
		testing.equal(part(plus, 0).binding, x.id)
		testing.equal(part(plus, 1).binding, x.id)
		pass.numeric.get(plus.id)
	})
	testing.equal(choices, arrays.of("int", "float"))
}

dependent_errors = () {
	code = "a : String = b\nb : Int = c\nc = missing\nd : Int = \"bad\""
	(_, errors) = program(code, check = #Some(typing.create()))
	lines = arrays.map(errors, (e) { options.or_panic(e.at).line })
	testing.equal(lines, arrays.of(3, 4))
}
