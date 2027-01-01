// SPDX-License-Identifier: GPL-3.0-or-later

// A compile-time invocation calls the original i function under the
// restricted host [7.1]. Closed syntax arguments travel separately.
// The generated main program keeps only the returned data or syntax.

(
	compiler/access,
	(#Bindings, binding) = compiler/bindings,
	compiler/checking,
	(#Coverage) = compiler/coverage,
	(#Toolchain) = compiler/driver/toolchain,
	compiler/emission,
	(#Program) = compiler/expansion/execute,
	compiler/expansion/stream,
	compiler/expansion/trees,
	compiler/expansion/values,
	(#Fault, fail) = compiler/faults,
	(Evaluate) = compiler/invocations,
	(#Module, #Modules) = compiler/modules,
	(#Node, binary, node, part, unary) = compiler/syntax,
	(#Table) = compiler/tables,
	(#Token) = compiler/tokens,
	(#Typing) = compiler/typing,
	(bound) = std/core,
)

(
	evaluator,
)

Programs = #Table[(Int, Array[String]), (#Node, #Program)]

attempt = [A, N](t : #Token, run : () <- (..N, #Fail[#Fault]) -> A) <- (_ : #Fail[#Fault]) -> A {
	catch(run)
	|> (#Ok(data)) { data }
	 & (#Error(cause)) {
		detail = @if(cause.message == "", "", "\n" <> cause.message)
		fail("7.1", t.at, "The compile-time call failed." <> detail)
	 }
}

prepare = (m : #Module, x : #Node, args : #Node, points : Option[#Coverage]) <- (
	defs : #Bindings,
	_    : #Modules,
	_    : #Typing,
	_    : #Scope,
	_    : #Fail[#Fault],
) -> (#Node, #Program) {
	t = x.token
	fn = #Node(..node("var", t, binding(x.binding).target.name), id = defs.fresh(), binding = x.binding, arguments = x.arguments)
	call = #Node(..binary("call", t, fn, part(x, 0)), id = defs.fresh())
	result = checking.call(m.id, call)
	attempt(t, () {
		body = #Node(..call, parts = arrays.of(fn, args))
		params = #Node(..node("keys", t), id = defs.fresh())
		branch = #Node(..binary("branch", t, params, body), id = defs.fresh())
		action = #Node(..unary("function", t, branch), id = defs.fresh())
		output = emission.emit(#Some(action), points)
		(result, execute.prepare(output, options.is_some(points)))
	})
}

// After resolution an imported function is fixed. With only closed
// syntax arguments and no explicit type arguments, the labels in order
// determine the entire call. Instrumented calls have their own points.
invoke = (tc : #Toolchain, m : #Module, x : #Node, points : Option[#Coverage], programs : Programs) <- (
	defs : #Bindings,
	_    : #Modules,
	_    : #Typing,
	_    : #Scope,
	_    : #Fail[#Fault],
) -> (#Node, String) {
	foundation = options.or_panic(modules.find("%"))
	syntax = bindings.lookup(access.scope_of(foundation), "#Syntax")
	(args, inputs) = stream.inputs(part(x, 0), syntax)
	file = binding(x.binding).target.token.at.file
	shared = options.is_none(points) && arrays.is_empty(x.arguments) && defs.units.get(file).state == "done" &&
		arrays.all(args.parts, (arg) { arg.form == "input" })
	run = ((result : #Node, program : #Program)) {
		text = attempt(x.token, () { execute.run(tc, m, program, inputs, points) })
		(result, text)
	}
	@if(shared, {
		key = (x.binding, arrays.map(args.parts, (arg) { arg.label }))
		programs.find(key)
		|> (#Some(pair)) { run(pair) }
		 & (#None()) {
			pair = prepare(m, x, args, points)
			programs.put(key, pair)
			run(pair)
		 }
	}, scopes.run(() { run(prepare(m, x, args, points)) }))
}

evaluate = (tc : #Toolchain, m : #Module, x : #Node, definitions : Bool, points : Option[#Coverage], serial : () -> Int, programs : Programs) <- (
	_ : #Bindings,
	_ : #Modules,
	_ : #Typing,
	_ : #Scope,
	_ : #Fail[#Fault],
) -> #Node {
	t = x.token
	(result, text) = invoke(tc, m, x, points, programs)
	@if(strings.starts_with(text, "syntax\n"), {
		tree = stream.read(strings.skip(text, 7), x)
		trees.result(tree, t, serial(), definitions)
	}, values.read(text, x, result, definitions))
}

// evaluator binds this compilation's services. A call has a private type
// checker and private copies of tables that inference or specialization can
// change. Persistent maps share the definitions in the parent pass.
evaluator = (tc : #Toolchain, points : Option[#Coverage]) <- (defs : #Bindings, _ : #Modules, _ : #Scope) -> Evaluate {
	serial = tables.counter()
	programs = tables.table[(Int, Array[String]), (#Node, #Program)]()
	bound(((m : #Module, x : #Node, definitions : Bool)) {
		local = #Bindings(
			..defs,
			definitions = tables.copy(defs.definitions),
			used        = tables.copy(defs.used),
			exposed     = tables.copy(defs.exposed),
			models      = tables.copy(defs.models),
			empty_types = tables.copy(defs.empty_types),
		)
		catch(() { evaluate(tc, m, x, definitions, points, serial, programs) <- (local, typing.create()) })
	})
}
