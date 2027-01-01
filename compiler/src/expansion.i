// SPDX-License-Identifier: GPL-3.0-or-later

// A compile-time invocation calls the original i function under the
// restricted host [7.1]. Check the call before separating syntax inputs.
// The generated main program keeps only the returned data or syntax.

(
	compiler/access,
	(#Bindings, binding) = compiler/bindings,
	compiler/checking,
	(#Coverage) = compiler/coverage,
	(#Toolchain) = compiler/driver/toolchain,
	compiler/emission,
	compiler/expansion/execute,
	compiler/expansion/stream,
	compiler/expansion/trees,
	compiler/expansion/values,
	(#Fault, fail) = compiler/faults,
	(Evaluate) = compiler/invocations,
	(#Module, #Modules) = compiler/modules,
	(#Node, binary, node, part, unary) = compiler/syntax,
	compiler/tables,
	(#Typing) = compiler/typing,
	(bound) = std/core,
)

(
	evaluator,
)

invoke = (tc : #Toolchain, m : #Module, call : #Node, points : Option[#Coverage]) <- (
	defs : #Bindings,
	_    : #Modules,
	_    : #Typing,
	_    : #Fail[#Fault],
) -> String {
	foundation = options.or_panic(modules.find("%"))
	syntax = bindings.lookup(access.scope_of(foundation), "#Syntax")
	(args, inputs) = stream.inputs(part(call, 1), syntax)
	t = call.token
	body = #Node(..call, parts = arrays.of(part(call, 0), args))
	params = #Node(..node("keys", t), id = defs.fresh())
	branch = #Node(..binary("branch", t, params, body), id = defs.fresh())
	action = #Node(..unary("function", t, branch), id = defs.fresh())
	output = emission.emit(#Some(action), points)
	execute.run(tc, m, output, inputs, points)
}

evaluate = (tc : #Toolchain, m : #Module, x : #Node, definitions : Bool, points : Option[#Coverage], serial : () -> Int) <- (
	defs : #Bindings,
	_    : #Modules,
	_    : #Typing,
	_    : #Fail[#Fault],
) -> #Node {
	t = x.token
	fn = #Node(..node("var", t, binding(x.binding).target.name), id = defs.fresh(), binding = x.binding, arguments = x.arguments)
	call = #Node(..binary("call", t, fn, part(x, 0)), id = defs.fresh())
	result = checking.call(m.id, call)
	text = catch(() { invoke(tc, m, call, points) })
		|> (#Ok(data)) { data }
		 & (#Error(cause)) {
			detail = @if(cause.message == "", "", "\n" <> cause.message)
			fail("7.1", t.at, "The compile-time call failed." <> detail)
		 }
	@if(strings.starts_with(text, "syntax\n"), {
		tree = stream.read(strings.skip(text, 7), x)
		trees.result(tree, t, serial(), definitions)
	}, values.read(text, x, result, definitions))
}

// evaluator binds this compilation's services. A call has a private type
// checker and private copies of tables that inference or specialization can
// change. Persistent maps share the definitions in the parent pass.
evaluator = (tc : #Toolchain, points : Option[#Coverage]) <- (defs : #Bindings, _ : #Modules) -> Evaluate {
	serial = tables.counter()
	bound(((m : #Module, x : #Node, definitions : Bool)) {
		local = #Bindings(
			..defs,
			definitions = tables.copy(defs.definitions),
			used        = tables.copy(defs.used),
			exposed     = tables.copy(defs.exposed),
			models      = tables.copy(defs.models),
		)
		catch(() { evaluate(tc, m, x, definitions, points, serial) <- (local, typing.create()) })
	})
}
