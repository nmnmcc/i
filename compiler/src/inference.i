// SPDX-License-Identifier: GPL-3.0-or-later

// Infer one expression at a time [4]. A forward name can first supply its
// signature. A recursive group then supplies estimates from a common earlier round.

(
	(empty, fits, overlaps, unite) = compiler/algebra,
	(#Bindings, binding) = compiler/bindings,
	compiler/check/arguments,
	compiler/check/calls,
	compiler/check/functions,
	(require) = compiler/check/messages,
	compiler/check/patterns,
	compiler/check/records,
	compiler/check/services,
	(kind) = compiler/emit/kinds,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(substitute) = compiler/syntax/changes,
	(arrow, atom, base, describe, expand, keys, named, reference) = compiler/types,
	(#Context, #Typing, foundation, inner, known, none, position_names, save, unused) = compiler/typing,
)

(
	constructor,
	infer,
	statement,
)

// constructor gives the function type of a nominal type used as a value.
constructor = (target : #Node) -> #Node {
	body = part(target, 0)
	params = arrays.append(body.parameters, target.parameters)
	result = #Node(..reference(target), arguments = arrays.map(params, named))
	input = #Node(..body, parameters = arrays.of())
	#Node(..arrow(input, result), parameters = body.parameters)
}

widen = (t : #Node) -> #Node {
	@if(t.form == "choice", unite(widen(part(t, 0)), widen(part(t, 1))), base(t))
}

widen_outputs = (t : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	@if(t.form == "arrow", {
		#Node(..t, parts = arrays.of(part(t, 0), widen(part(t, 1))))
	}, #Node(..t, parts = arrays.map(t.parts, widen_outputs)))
}

estimate = (c : #Context, group : Array[Int]) <- (_ : #Bindings, _ : #Modules, pass : #Typing, _ : #Fail[#Fault]) -> () {
	first = arrays.at(group, 0)
	@if(pass.estimated.has(first), (), {
		pass.estimated.put(first, ())
		root = binding(first).target
		scope = #Context(..inner(c), file = root.token.at.file, estimating = #True())
		estimate_one = (id : Int, signature : Bool) {
			fn = options.or_panic(binding(id).value)
			functions.check(infer, scope, fn, none, signature)
		}
		arrays.each(group, (id) { pass.types.put(id, estimate_one(id, #True())) })
		// Every member sees the preceding estimates until all outputs are known.
		half = arrays.length(group) + 2
		round = (n : Int) -> () {
			@if(n >= 2 * half, {
				fail("4.11", root.token.at, "The type of '" <> root.name <> "' keeps growing. Write its result type.")
			}, ())
			next = arrays.map(group, (id) {
				t = estimate_one(id, #False())
				@if(n >= half, widen_outputs(t), t)
			})
			done = arrays.all(arrays.zip(group, next), ((id, t)) { fits(t, pass.types.get(id)) })
			arrays.each_indexed(group, (i, id) { pass.types.put(id, arrays.at(next, i)) })
			@if(done, (), round(n + 1))
		}
		round(0)
	})
}

group_of = (c : #Context, id : Int) <- (defs : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> () {
	options.each(defs.groups.find(id), (items) { estimate(c, items) })
}

definition = (c : #Context, id : Int) <- (_ : #Bindings, _ : #Modules, pass : #Typing, _ : #Fail[#Fault]) -> #Node {
	b = binding(id)
	x = b.target
	@if(x.form == "define", constructor(x), {
		group_of(c, id)
		pass.types.find(id)
		|> (#Some(t)) { t }
		 & (#None()) {
			(x.annotation, b.value)
			|> ((#Some(t), _)) { t }
			 & ((_, #None())) { named("?") }
			 & ((_, #Some(value))) {
				@if(pass.checking.has(id), fail("3.11", x.token.at, "'" <> x.name <> "' is used before it has a value."), ())
				pass.checking.put(id, ())
				local = #Context(..inner(c), file = x.token.at.file)
				@if(value.form == "function", pass.types.put(id, functions.check(infer, local, value, none, #True())), ())
				t = save(x, infer(local, value, none))
				pass.checking.remove(id)
				t
			 }
		 }
	})
}

compare_values = (x : #Node, a : #Node, b : #Node) <- (_ : #Bindings, _ : #Modules, pass : #Typing, _ : #Fail[#Fault]) -> #Node {
	restricted = (t : #Node) { patterns.parameter(t) || not(fits(t, named("Data"))) }
	@if(not(overlaps(a, b)) || { restricted(a) && restricted(b) }, {
		fail("4.15", x.token.at, "Cannot compare " <> describe(a) <> " and " <> describe(b) <> ".")
	}, ())
	left = base(expand(a))
	right = base(expand(b))
	@if(atom(left, "Int") && atom(right, "Int"), pass.numeric.put(x.id, "int"), {
		@if(atom(left, "Float") && atom(right, "Float"), pass.numeric.put(x.id, "float"), pass.numeric.remove(x.id))
	})
	foundation("Bool")
}

operator = (c : #Context, x : #Node) <- (_ : #Bindings, _ : #Modules, pass : #Typing, _ : #Fail[#Fault]) -> #Node {
	a = infer(c, part(x, 0), none)
	b = @if(arrays.length(x.parts) == 2, infer(c, part(x, 1), none), none)
	x.name
	|> (_ : "&&" | "||") {
		bool = foundation("Bool")
		require(part(x, 0), a, bool, "3.9")
		require(part(x, 1), b, bool, "3.9")
		bool
	}
	 & (_ : "==" | "!=") { compare_values(x, a, b) }
	 & ("<>") {
		require(x, a, named("String"), "4.5")
		require(x, b, named("String"), "4.5")
		named("String")
	 }
	 & (op) {
		both = (t : #Node) { fits(a, t) && { not(known(b)) || fits(b, t) } }
		ints = both(named("Int"))
		floats = both(named("Float"))
		@if(not(ints || floats), fail("4.5", x.token.at, "Expected matching numeric operands for '" <> op <> "'."), ())
		@if(ints && floats && not(c.estimating) && not(empty(a)) && { not(known(b)) || not(empty(b)) }, {
			fail("4.5", x.token.at, "Cannot determine the numeric type of '" <> op <> "'.")
		}, ())
		pass.numeric.put(x.id, @if(ints, "int", "float"))
		@if(strings.starts_with(op, "<") || strings.starts_with(op, ">"), foundation("Bool"), {
			named(@if(ints && floats, "?", @if(ints, "Int", "Float")))
		})
	 }
}

// lends_nothing means that a function with plain values returns a value that is no number, and has no argument with it.
lends_nothing = (type : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	t = expand(type)
	counted = (x : #Node) -> Bool { x.rest != "single" || options.is_some(x.fallback) || kind(x) == "value" }
	t.form == "arrow" && kind(part(t, 1)) == "value" && not(arrays.exists(part(t, 0).parts, counted))
}

// statement checks the binding or expression of a block. Only a top-level
// statement can introduce an external function.
statement = (c : #Context, s : #Node, top : Bool) <- (_ : #Bindings, _ : #Modules, pass : #Typing, _ : #Fail[#Fault]) -> () {
	s.form
	|> ("define") { () }
	 & ("bind") {
		target = part(s, 0)
		value = part(s, 1)
		written = options.default_value(target.annotation, none)
		@if(value.form == "foreign", {
			@if(value.label == "plain" && lends_nothing(written), {
				fail("6.2", target.token.at, "A function with plain values lends its result, so it needs an argument that can have it.")
			}, ())
			pass.types.put(target.id, written)
		}, {
			group_of(c, target.id)
			@if(target.form == "var" && value.form == "function" && not(known(written)) && not(pass.types.has(target.id)), {
				pass.types.put(target.id, functions.check(infer, c, value, none, #True()))
			}, ())
			t = infer(c, value, written)
			@if(known(written), require(s, t, written, "4.12"), ())
			_ = patterns.check(infer, c, target, @if(known(written), written, t), position_names(target), #False())
			@if(target.form != "var" && not(c.estimating) && not(fits(t, patterns.matches(target, t))), {
				fail("4.7", target.token.at, "The binding does not handle every value.")
			}, ())
			@if(top, (), unused(target))
		})
	 }
	 & (_) { require(s, infer(c, s, none), keys(), "4.12") }
}

access = (c : #Context, x : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	@if(x.binding != 0, {
		restricted = x.name == "#Foreign" || x.name == "#Compiler"
		@if(restricted && modules.module(c.file).path != "std/host" && modules.module(binding(x.binding).target.token.at.file).path == "%", {
			fail("4.15", x.token.at, "The constructor '" <> x.name <> "' is private.")
		}, ())
		definition(c, x.binding)
	}, {
		@if(x.form == "var", fail("3.10", x.token.at, "The name '" <> x.name <> "' is not defined."), ())
		receiver = infer(c, part(x, 0), none)
		records.visible(c.file, x, receiver)
		numeric = x.token.kind == "int"
		pos = @if(numeric, options.default_value(strings.parse_int(x.name), -1), -1)
		@if(numeric && { pos < 0 || pos > 2147483647 || strings.starts_with(x.name, "-") }, {
			fail("4.13", x.token.at, describe(receiver) <> " has no key '" <> x.name <> "'.")
		}, ())
		records.member(x, receiver, pos, @if(numeric, "", x.name), #True())
	})
}

call = (c : #Context, x : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	original = part(x, 0)
	fn = #Node(..original, arguments = arrays.of())
	callee = @if(fn.form != "function", infer(c, fn, none), none)
	actual = arguments.check(infer, c, expand(callee), part(x, 1), original.arguments)
	t = @if(known(callee), callee, infer(c, fn, arrow(actual, named("?"))))
	calls.apply(c, x, t, actual, original.arguments, #True())
}

expression = (c : #Context, x : #Node, expected : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	x.form
	|> ("frozen") {
		t = options.or_panic(x.annotation)
		arrays.each(x.needs, (item) { require(item, infer(c, item, t), t, "7.2") })
		t
	}
	 & ("literal") { x }
	 & (_ : "var" | "get") { access(c, x) }
	 & ("keys") { records.infer_set(infer, c, x, expected) }
	 & ("function") { functions.check(infer, c, x, expected, #False()) }
	 & ("call") { call(c, x) }
	 & ("op") { operator(c, x) }
	 & ("macro" ? x.name == "if") {
		args = part(x, 0)
		@if(arrays.length(args.parts) != 3, fail("7.1", x.token.at, "Expected three arguments to '@if'."), ())
		require(x, infer(c, part(args, 0), none), foundation("Bool"), "4.5")
		yes = infer(c, part(args, 1), expected)
		no = infer(c, part(args, 2), expected)
		unite(yes, no)
	 }
	 & ("block") {
		last = arrays.length(x.parts) - 1
		arrays.each(arrays.take(x.parts, last), (s) { statement(c, s, #False()) })
		infer(c, part(x, last), expected)
	 }
	 & ("provide") { services.provide(infer, c, x, expected) }
	 & ("quote") { foundation("#Syntax") }
	 & (_) { none }
}

// infer checks an expression and records its type. An explicit application can leave
// some parameters free. A call uses its own arguments to fill those places instead.
infer = (c : #Context, x : #Node, expected : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	t = expression(c, x, expected)
	type = @if(known(t) && not(arrays.is_empty(x.arguments)), {
		fn = expand(t)
		count = arrays.length(fn.parameters)
		@if(count != arrays.length(x.arguments), fail("4.10", x.token.at, "Expected " <> show(count) <> " type arguments."), ())
		remaining = arrays.choose(arrays.zip(fn.parameters, x.arguments), ((name, arg)) {
			@if(known(arg), #None(), #Some(name))
		})
		#Node(..substitute(fn, fn.parameters, x.arguments), parameters = remaining)
	}, @if(known(t), t, named("?")))
	save(x, type)
}
