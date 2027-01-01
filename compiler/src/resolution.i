// SPDX-License-Identifier: GPL-3.0-or-later

// Name resolution [3.10]. Collect declarations first, including those in a later
// statement. Resolve an imported module before resolving uses of the names it exports.
// Compile-time invocations are ordered by the dependencies of their arguments [7.1].

(
	(#Context) = compiler/access,
	(#Bindings, #Scope, #Unit, binding) = compiler/bindings,
	(#Place) = compiler/core,
	compiler/declarations,
	(#Fault, #Faults, fail) = compiler/faults,
	compiler/groups,
	(#Call, #Calls, Evaluate, replaced) = compiler/invocations,
	(#Module, #Modules) = compiler/modules,
	compiler/parameters,
	compiler/parser,
	(#Writing) = compiler/quotation,
	(#Import, #Node, part, synthetic) = compiler/syntax,
	(numbered) = compiler/syntax/changes,
	compiler/tables,
	compiler/templates,
	(bound) = std/core,
)

(
	resolve,
	annotation,
)

prelude = () <- (_ : #Modules) -> #Module { options.or_panic(modules.find("std/prelude")) }

standard = () <- (_ : #Modules) -> Bool {
	modules.layout().project |> (#Some(pkg)) { pkg.name == "std" } & (#None()) { #False() }
}

required = (item : #Import) -> #Module {
	m = modules.find(item.path)
		|> (#Some(found)) { found }
		 & (#None() ? item.at.file == prelude().id) {
			found = modules.prelude(item)
			declarations.loaded()
			found
		 }
		 & (#None()) { faults.give_up(item.at) }
	resolve_module(m)
	m
}

implicit = (name : String) -> Int {
	from = arrays.find(prelude().tree.imports, (item) { arrays.exists(item.names, (pair) { pair.1 == name }) })
	from
	|> (#None()) { 0 }
	 & (#Some(item)) {
		m = required(item)
		id = bindings.lookup(access.scope_of(m), name)
		@if(id == 0 || not(access.exported(m, name)), fail("3.14", item.at, "No export '" <> name <> "' in " <> item.path <> "."), id)
	 }
}

lookup = (r : #Context, name : String) -> Int {
	local = bindings.lookup(r.scope, name)
	@if(local != 0 || r.module.path == "%", local, {
		id = @if(access.implicit(r.module), implicit(name), 0)
		@if(id != 0, id, bindings.lookup(access.scope_of(options.or_panic(modules.find("%"))), name))
	})
}

imported = (r : #Context, alias : String) <- (defs : #Bindings) -> Option[#Module] {
	in_module = (m : #Module) { arrays.find(m.tree.imports, (item) { access.alias(item) == alias }) }
	found = in_module(r.module)
		|> (#None() ? access.implicit(r.module)) { in_module(prelude()) }
		 & (item) { item }
	options.map(found, (item) {
		defs.imports.put(item.at, ())
		required(item)
	})
}

find = (r : #Context, site : #Node, name : String, construct : Bool) -> Int {
	at = site.token.at
	id = (strings.index_of(name, "~"), strings.index_of(name, "."))
		|> ((#Some(i), _)) {
			key = strings.take(name, i)
			modules.find(strings.skip(name, i + 1))
			|> (#Some(m)) { maps.get_or(access.scope_of(m).names, key, 0) }
			 & (#None()) { 0 }
		}
		 & ((_, #Some(i))) {
			alias = strings.take(name, i)
			key = strings.skip(name, i + 1)
			m = imported(r, alias)
				|> (#Some(found)) { found }
				 & (#None()) { fail("3.10", at, "'" <> alias <> "' is not an imported module.") }
			scope = access.scope_of(m)
			@if(m.damaged && not(maps.contains_key(scope.names, key)), faults.give_up(at), ())
			@if(access.exported(m, key), (), access.missing(site, alias, m, key))
			@if(construct && not(access.open(m, key)), {
				fail("3.14", at, "The module '" <> alias <> "' exports the type '" <> key <> "'. Its constructor is private.")
			}, ())
			bindings.lookup(scope, key)
		 }
		 & (_) { lookup(r, name) }
	access.check(r, site, name, construct, id)
}

// A template qualifies free names from its own module. An unknown name is deliberately
// left for the context that receives the expansion.
qualify = (r : #Context, name : String, at : #Place) -> Option[String] {
	id = strings.index_of(name, ".")
		|> (#None()) { lookup(r, name) }
		 & (#Some(i)) {
			key = strings.skip(name, i + 1)
			imported(r, strings.take(name, i))
			|> (#Some(m) ? access.exported(m, key)) { bindings.lookup(access.scope_of(m), key) }
			 & (_) { 0 }
		 }
	@if(id == 0, #None(), {
		target = binding(id)
		access.record(r, target, name, #False(), at)
		templates.qualified(target)
	})
}

builtin : (String) -> Bool =
	  (_ : "Any" | "Data" | "Never" | "Int" | "Float" | "String" | "Array" | "Bytes" | "Handle") { #True() }
	& (_) { #False() }

applied = (t : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	def = binding(t.binding).target
	@if(def.form != "define", t, {
		body = part(def, 0)
		count = arrays.length(t.arguments)
		@if(arrays.length(body.parameters) != count && not(body.form == "arrow" && count == 0), {
			fail("4.2", t.token.at, "Wrong number of type arguments for '" <> t.name <> "'.")
		}, ())
		args = arrays.map_indexed(t.arguments, (i, arg) {
			row = arg.form == "keys" && i < arrays.length(body.parameters) && parameters.need(body, arrays.at(body.parameters, i))
			@if(row, #Node(..arg, row = #True()), arg)
		})
		closed = arrays.map(def.parameters, (name) { synthetic("named", name) })
		#Node(..t, arguments = arrays.append(args, closed))
	})
}

named = (r : #Context, x : #Node) -> #Node {
	@if(x.name == "Bytes", {
		id = lookup(r, x.name)
		@if(id == 0, (), access.record(r, binding(id), x.name, #False(), x.token.at))
	}, ())
	name = @if(x.name == "ByteSequence", "Bytes", x.name)
	known = builtin(name) || arrays.contains(r.scope.parameters, name)
	id = @if(known, 0, find(r, x, name, #False()))
	plain = @if(id != 0 && strings.contains(name, "~"), binding(id).target.name, name)
	@if({ plain == "Array" || plain == "Handle" } && arrays.length(x.arguments) != 1, {
		fail("4.2", x.token.at, plain <> " takes one type argument.")
	}, ())
	t = #Node(..x, name = plain, binding = id)
	@if(id == 0, t, applied(t))
}

type = (outer : #Context, x : #Node) -> #Node {
	@if(x.form == "insert", fail("7.2", x.token.at, "An insertion requires a template."), ())
	r = @if(arrays.is_empty(x.parameters), outer, #Context(..outer, scope = bindings.parameters(outer.scope, x.parameters)))
	t = @if(x.form == "named", named(r, x), x)
	child = (item : #Node) { type(r, item) }
	args = arrays.map(t.arguments, (arg) {
		@if(arg.form == "hole", fail("3.5", t.token.at, "A type must specify its arguments."), child(arg))
	})
	#Node(..t, arguments = args, parts = arrays.map(t.parts, child), needs = arrays.map(t.needs, child))
}

variable = (name : String) -> String {
	@if(strings.starts_with(name, "_"), strings.skip(name, 1), name)
}

pattern = (r : #Context, x : #Node) <- (defs : #Bindings) -> #Node {
	@if(x.form == "insert", fail("7.2", x.token.at, "An insertion requires a template."), ())
	keys = @if(x.form != "keys", x, {
		id = @if(x.name == "", 0, find(r, x, x.name, #True()))
		names = tables.table[String, ()]()
		items = arrays.map(x.parts, (item) {
			@if(item.form == "var" && item.name != "_", {
				name = variable(item.name)
				@if(names.has(name), fail("3.10", item.token.at, "Repeated binding '" <> name <> "'."), names.put(name, ()))
			}, ())
			pattern(r, item)
		})
		guard = options.map(x.guard, (item) { expression(r, item) })
		#Node(..x, binding = id, parts = items, guard = guard)
	})
	annotation = options.map(keys.annotation, (t) { type(r, t) })
	fallback = options.map(keys.fallback, (value) { expression(r, value) })
	result = #Node(..keys, annotation = annotation, fallback = fallback)
	@if(x.form == "var" && defs.definitions.has(x.id), bindings.update(result, binding(x.id).value), ())
	result
}

function = (r : #Context, x : #Node) -> #Node {
	params = @if(arrays.is_empty(x.parameters) && x.binding != 0, {
		binding(x.binding).target.annotation |> (#Some(t)) { t.parameters } & (#None()) { x.parameters }
	}, x.parameters)
	fn = bindings.parameters(bindings.nested(r.scope, x.id), params)
	branches = arrays.map(x.parts, (branch) {
		(services, reversed) = arrays.fold(branch.needs, (bindings.nested(fn), #Nil()), ((scope : #Scope, items : List[#Node]), item) {
			t = type(#Context(..r, scope = fn), options.or_panic(item.annotation))
			service = #Node(..item, annotation = #Some(t))
			(bindings.declare(scope, service, r.statement), #Cons(service, items))
		})
		args = part(branch, 0)
		inner = #Context(..r, scope = bindings.declare(services, args, r.statement))
		input = pattern(inner, args)
		result = options.map(branch.annotation, (t) { type(inner, t) })
		body = expression(inner, part(branch, 1))
		#Node(..branch, parts = arrays.of(input, body), annotation = result, needs = lists.to_array(lists.reverse(reversed)))
	})
	#Node(..x, parts = branches)
}

quote = (r : #Context, x : #Node, hygienic : Bool) -> #Node {
	names = bound(((name : String, at : #Place)) { qualify(r, name, at) })
	w = #Writing(..quotation.plain(), hygienic = hygienic, qualify = names)
	value = quotation.expression(w, x)
	templates.freeze(x, value, bound((item : #Node) { expression(r, item) }))
}

macro = (r : #Context, x : #Node, definitions : Bool) -> #Node {
	id = find(r, x, x.name, #False())
	target = binding(id).target
	@if(target.name == "if" && modules.module(target.token.at.file).path == "std/core", {
		@if(definitions, fail("7.1", x.token.at, "Expected definitions."), ())
		#Node(..x, name = "if", parts = arrays.of(expression(r, part(x, 0))))
	}, {
		call = #Call(context = r, node = #Node(..x, binding = id), definitions = definitions)
		prepared = invocations.prepare(call, bound((arg : #Node) { quote(r, arg, #False()) }))
		args = expression(r, part(prepared, 0))
		result = #Node(..prepared, parts = arrays.of(args))
		@if(definitions, expand(#Call(..call, node = result)), {
			invocations.queue(r, result)
			result
		})
	})
}

get = (r : #Context, x : #Node) -> #Node {
	receiver = part(x, 0)
	construct = x.token.kind == "type"
	module = receiver.form == "var" && { lookup(r, receiver.name) == 0 || construct } && options.is_some(imported(r, receiver.name))
	@if(module, {
		#Node(..x, binding = find(r, x, receiver.name <> "." <> x.name, construct))
	}, #Node(..x, parts = arrays.of(expression(r, receiver))))
}

with_types = (r : #Context, x : #Node) -> #Node {
	@if(arrays.is_empty(x.arguments), x, {
		#Node(..x, arguments = arrays.map(x.arguments, (t) { type(r, t) }))
	})
}

expression = (r : #Context, value : #Node) -> #Node {
	@if(value.form == "macro" && value.name == "extern", {
		fail("6.1", value.token.at, "Use @extern as the value of a typed top-level definition.")
	}, ())
	x = with_types(r, value)
	x.form
	|> ("var") { #Node(..x, binding = find(r, x, x.name, x.token.kind == "type")) }
	 & ("get") { get(r, x) }
	 & ("function") { function(r, x) }
	 & ("block") {
		(scope, body, _) = declarations.block(bindings.nested(r.scope), x)
		block(#Context(..r, scope = scope), body)
	 }
	 & ("macro") { macro(r, x, #False()) }
	 & ("quote") {
		value = quote(r, part(x, 0), #True())
		#Node(..value, id = x.id, point = x.point, label = x.label, rest = x.rest)
	 }
	 & ("frozen") { x }
	 & ("insert") { fail("7.2", x.token.at, "An insertion requires a template.") }
	 & (_) {
		@if(arrays.is_empty(x.parts), x, #Node(..x, parts = arrays.map(x.parts, (item) { expression(r, item) })))
	 }
}

statement = (r : #Context, s : #Node) -> #Node {
	s.form
	|> ("define") {
		result = #Node(..s, parts = arrays.of(type(r, part(s, 0))))
		bindings.update(result, #None())
		result
	}
	 & ("bind") {
		target = pattern(r, part(s, 0))
		value = expression(r, part(s, 1))
		@if(target.form == "var", bindings.update(target, #Some(value)), ())
		#Node(..s, parts = arrays.of(target, value))
	 }
	 & (_) { expression(r, s) }
}

checked = (r : #Context, s : #Node) -> #Node {
	@if(r.statement == 0, statement(r, s), {
		faults.attempt(() { statement(r, s) }, () {
			bindings.invalidate(r.statement)
			s
		})
	})
}

// A top-level invocation contributes statements in place. Introduce their names before
// resolving any of their bodies, just as for a block written by hand.
block = (r : #Context, body : #Node) <- (defs : #Bindings) -> #Node {
	visit = (scope : #Scope, todo : List[#Node], before : List[#Node]) -> List[#Node] {
		todo
		|> (#Nil()) { before }
		 & (#Cons(s, rest) ? scope.top && s.form == "macro") {
			(next, statements, kept) = faults.attempt(() {
				context = #Context(..r, scope = scope, statement = 0)
				@if(s.name == "extern", fail("6.1", s.token.at, "Use @extern as the value of a typed top-level definition."), ())
				// A macro that adds definitions can run earlier statements. Make
				// the resolved prefix available to the emitter before expanding it.
				prefix = #Node(..body, parts = lists.to_array(lists.reverse(before)))
				defs.units.put(r.module.id, #Unit(..defs.units.get(r.module.id), body = prefix))
				generated = macro(context, with_types(context, s), #True())
				(after, declared, libraries) = declarations.block(scope, generated)
				unit = defs.units.get(r.module.id)
				all = arrays.distinct(arrays.append(unit.libraries, libraries))
				defs.units.put(r.module.id, #Unit(..unit, scope = after, libraries = all))
				(after, lists.append(lists.from_array(declared.parts), rest), before)
			}, () {
				// Keep a failed invocation until analysis removes all invalid statements.
				bindings.invalidate(s.id)
				(scope, rest, #Cons(s, before))
			})
			visit(next, statements, kept)
		 }
		 & (#Cons(s, rest)) {
			context = #Context(..r, scope = scope, statement = @if(scope.top, s.id, r.statement))
			item = checked(context, s)
			visit(scope, rest, #Cons(item, before))
		 }
	}
	items = visit(r.scope, lists.from_array(body.parts), #Nil())
	result = #Node(..body, parts = lists.to_array(lists.reverse(items)))
	groups.types(result)
	result
}

// Expansion follows only the value dependencies of a call. Local names inside those
// definitions are valid. Names local to the call site have no compile-time value.
dependency = (owner : #Call, x : #Node, seen : tables.#Table[Int, ()]) <- (calls : #Calls) -> () {
	at = owner.node.token.at
	@if(x.id == owner.node.id, fail("7.1", at, "The compile-time call depends on itself."), ())
	@if(x.form == "macro" && x.binding != 0 && not(calls.results.has(x.id)), {
		calls.pending.find(x.id)
		|> (#Some(other)) {
			_ = expand(other)
			()
		}
		 & (#None()) { fail("7.1", at, "The compile-time call depends on a later definition.") }
	}, ())
	current = options.default_value(calls.results.find(x.id), x)
	@if(current.form == "var" || current.form == "get", {
		@if(current.binding == 0, (), {
			id = current.binding
			b = binding(id)
			@if(b.global == 0, {
				scope = owner.context.scope
				visible = maps.get(scope.names, b.target.name) == #Some(id) || arrays.exists(lists.to_array(scope.outer), (names) {
					maps.get(names, b.target.name) == #Some(id)
				})
				@if(visible, fail("7.1", current.token.at, "The local name '" <> b.target.name <> "' has no value at compile time."), ())
			}, {
				@if(b.statement != 0 && bindings.invalid(b.statement), faults.give_up(at), ())
				invocations.earlier(owner, b)
				@if(seen.has(id), (), {
					seen.put(id, ())
					options.each(b.value, (value) {
						dependency(owner, value, seen)
						@if(b.target.token.at.file == owner.context.module.id, bindings.update(b.target, #Some(replaced(value))), ())
					})
				})
			})
		})
	}, {
		visit = (item : #Node) { dependency(owner, item, seen) }
		options.each(current.guard, visit)
		options.each(current.fallback, visit)
		arrays.each(current.parts, visit)
	})
}

expand = (call : #Call) <- (defs : #Bindings, calls : #Calls) -> #Node {
	x = call.node
	r = call.context
	at = x.token.at
	@if(calls.active.has(x.id), fail("7.1", at, "Circular compile-time call."), ())
	target = binding(x.binding)
	@if(target.statement != 0 && bindings.invalid(target.statement), faults.give_up(at), ())
	calls.active.put(x.id, ())
	seen = tables.table[Int, ()]()
	options.each(target.value, (value) {
		dependency(call, value, seen)
		@if(target.target.token.at.file == r.module.id, bindings.update(target.target, #Some(replaced(value))), ())
	})
	dependency(call, part(x, 0), seen)
	args = replaced(x)
	// An earlier definition can itself contain an expanded invocation.
	// Keep its statement in sync with the value held by the binding.
	u = defs.units.get(r.module.id)
	defs.units.put(r.module.id, #Unit(..u, body = replaced(u.body)))
	output = results.or_raise(calls.evaluate((r.module, args, call.definitions)))
	value = numbered(output, defs.fresh)
	copy = #Node(..value, point = x.point, rest = x.rest, label = x.label)
	result = @if(call.definitions || copy.form == "frozen", copy, expression(r, copy))
	calls.results.put(x.id, result)
	calls.active.remove(x.id)
	result
}

pending = (m : #Module) <- (calls : #Calls) -> () {
	process = (count : Int) -> () {
		list = options.default_value(calls.order.find(m.id), #Nil())
		@if(lists.is_empty(list), (), {
			calls.order.remove(m.id)
			next = lists.fold(lists.reverse(list), count, (n, id) {
				task = calls.pending.get(id)
				at = task.node.token.at
				@if(n >= 4096, fail("7.1", at, "Too many nested macro invocations."), ())
				s = task.context.statement
				@if(calls.results.has(id) || { s != 0 && bindings.invalid(s) }, (), {
					faults.attempt(() {
						_ = expand(task)
						()
					}, () { @if(s == 0, (), bindings.invalidate(s)) })
				})
				n + 1
			})
			process(next)
		})
	}
	process(0)
}

resolve_module = (m : #Module) <- (defs : #Bindings, calls : #Calls) -> () {
	start = defs.units.get(m.id)
	@if(start.state != "declared", (), {
		active = #Unit(..start, state = "active")
		defs.units.put(m.id, active)
		arrays.each(m.tree.imports, (item) {
			@if(m.path == "std/prelude" && arrays.is_empty(item.names), (), options.each(modules.find(item.path), resolve_module))
		})
		scope = @if(m.path == "std/prelude" && not(standard()), start.scope, access.imports(m, start.scope))
		defs.units.put(m.id, #Unit(..active, scope = scope))
		r = #Context(module = m, scope = scope, statement = 0)
		body = block(r, start.body)
		current = #Unit(..defs.units.get(m.id), body = body)
		defs.units.put(m.id, current)
		result = @if(calls.order.has(m.id), {
			pending(m)
			replaced(body)
		}, body)
		defs.units.put(m.id, #Unit(..current, body = result, state = "done"))
		access.exports(m)
	})
}

// resolve binds all the names in a program. Constructing the evaluation service here keeps
// pending invocations local to this compilation.
resolve = (evaluate : Evaluate) <- (_ : #Bindings, _ : #Modules, _ : #Files, _ : #Faults, _ : #Fail[#Fault]) -> () {
	declarations.loaded()
	walk = () <- (_ : #Calls) {
		resolve_module(options.or_panic(modules.find("%")))
		resolve_module(options.or_panic(modules.find("std/host")))
		resolve_module(prelude())
		entry = options.map(modules.main(), (m) { m.id })
		all = standard()
		arrays.each(modules.order(), (m) {
			@if(all || access.implicit(m) || entry == #Some(m.id) || m.path == "std/$runner", resolve_module(m), ())
		})
		arrays.each(modules.tests(), resolve_module)
		@if(arrays.is_empty(modules.tests()), (), resolve_module(options.or_panic(modules.find("std/testing"))))
	}
	walk() <- (invocations.create(evaluate))
}

// annotation resolves a written type at the end of a module, for type assertions.
annotation = (m : #Module, source : String, evaluate : Evaluate) <- (defs : #Bindings, _ : #Modules, _ : #Files, _ : #Faults, _ : #Fail[#Fault]) -> #Node {
	body = parser.statements(m.id, "Expected = " <> source)
	@if(arrays.length(body.parts) != 1, fail("3.5", body.token.at, "Expected one type."), ())
	t = numbered(part(part(body, 0), 0), defs.fresh)
	type(#Context(module = m, scope = access.scope_of(m), statement = 0), t) <- (invocations.create(evaluate))
}
