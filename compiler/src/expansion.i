// SPDX-License-Identifier: GPL-3.0-or-later

// A compile-time invocation calls the original i function under the
// restricted host [7.1]. Closed syntax arguments travel separately.
// The generated main program keeps only the returned data or syntax.

(
	compiler/access,
	(#Bindings, binding) = compiler/bindings,
	compiler/checking,
	(#Coverage) = compiler/coverage,
	compiler/driver/cache,
	compiler/driver/storage,
	(#Toolchain) = compiler/driver/toolchain,
	compiler/emission,
	(#Program) = compiler/expansion/execute,
	compiler/expansion/stream,
	compiler/expansion/trees,
	compiler/expansion/values,
	(#Fault, fail) = compiler/faults,
	compiler/interfaces,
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

// The function of an invocation and the type of its result.
typed = (m : #Module, x : #Node) <- (defs : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> (#Node, #Node, #Node) {
	t = x.token
	fn = #Node(..node("var", t, binding(x.binding).target.name), id = defs.fresh(), binding = x.binding, arguments = x.arguments)
	call = #Node(..binary("call", t, fn, part(x, 0)), id = defs.fresh())
	(fn, call, checking.call(m.id, call))
}

prepare = (m : #Module, x : #Node, args : #Node, points : Option[#Coverage]) <- (
	defs : #Bindings,
	_    : #Modules,
	_    : #Typing,
	_    : #Scope,
	_    : #Fail[#Fault],
) -> (#Node, #Program) {
	t = x.token
	(fn, call, result) = typed(m, x)
	attempt(t, () {
		body = #Node(..call, parts = arrays.of(fn, args))
		params = #Node(..node("keys", t), id = defs.fresh())
		branch = #Node(..binary("branch", t, params, body), id = defs.fresh())
		action = #Node(..unary("function", t, branch), id = defs.fresh())
		output = emission.emit(#Some(action), points)
		(result, execute.prepare(output, options.is_some(points)))
	})
}

// Identify a call by the sources that it can run, to find its result without compiling it. Arguments that refer to
// nothing in the calling module are complete as they are. Otherwise that module counts as well, with the results of its
// earlier calls.
identify = (m : #Module, x : #Node, args : #Node, inputs : String) <- (_ : #Bindings, _ : #Modules) -> String {
	target = binding(x.binding).target
	file = target.token.at.file
	name = arrays.of("call", modules.module(file).path, target.name, inputs)
	digest = (code : String, site : Array[String]) -> String {
		@if(code == "", "", storage.digest(arrays.concat(arrays.of(name, arrays.of(code), site))))
	}
	closed = interfaces.expression(#Node(..args, arguments = x.arguments))
		|> (#Some((files, text))) { digest(interfaces.sources(arrays.append(files, arrays.of(file))), arrays.of(text)) }
		 & (#None()) { "" }
	@if(closed != "", closed, {
		at = x.token.at
		digest(interfaces.sources(arrays.of(file, m.id), m.id), arrays.of(m.path, show(at.line), show(at.column)))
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
	store = @if(options.is_none(points), cache.store(), #None())
	name = @if(options.is_none(store), "", identify(m, x, args, inputs))
	run = ((result : #Node, program : #Program)) {
		text = attempt(x.token, () { execute.run(tc, m, program, inputs, points, name) })
		(result, text)
	}
	found = options.flat_map(store, (known) { @if(name == "", #None(), known.find(name)) })
	@if(options.is_some(found), {
		text = options.or_panic(found)
		cache.record(m.id, "", arrays.of(), text)
		// Only data needs the type of the call.
		(@if(strings.starts_with(text, "syntax\n"), x, typed(m, x).2), text)
	}, @if(shared, {
		key = (x.binding, arrays.map(args.parts, (arg) { arg.label }))
		programs.find(key)
		|> (#Some(pair)) { run(pair) }
		 & (#None()) {
			pair = prepare(m, x, args, points)
			programs.put(key, pair)
			run(pair)
		 }
	}, scopes.run(() { run(prepare(m, x, args, points)) })))
}

// What a module contains depends on the results of its calls. A failed call counts too, so that the next one in the same
// place cannot take its name in the store.
remember = (m : #Module, text : String) <- (defs : #Bindings) -> () {
	before = options.default_value(defs.expanded.find(m.id), #Nil())
	defs.expanded.put(m.id, #Cons(storage.digest(arrays.of(text)), before))
}

evaluate = (tc : #Toolchain, m : #Module, x : #Node, definitions : Bool, points : Option[#Coverage], serial : () -> Int, programs : Programs) <- (
	_ : #Bindings,
	_ : #Modules,
	_ : #Typing,
	_ : #Scope,
	_ : #Fail[#Fault],
) -> #Node {
	t = x.token
	(result, text) = catch(() { invoke(tc, m, x, points, programs) })
		|> (#Ok(pair)) { pair }
		 & (#Error(fault)) {
			remember(m, "failed")
			raise(fault)
		 }
	remember(m, text)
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
