// SPDX-License-Identifier: GPL-3.0-or-later

// Checks that require the resolved tree but no inferred types. A definition can use
// a later value from a function only if that function is first used after the value.

(
	(fits, overlaps) = compiler/algebra,
	(#Bindings, #Unit, binding, lookup) = compiler/bindings,
	(#Fault, fail) = compiler/faults,
	compiler/groups,
	compiler/parameters,
	(#Node, part) = compiler/syntax,
	(check_alias, named, unknown) = compiler/types,
)

(
	unit,
)

order = (items : Array[#Node]) <- (_ : #Fail[#Fault]) -> () {
	_ = arrays.fold(items, (#False(), #False()), ((positions : Bool, labels : Bool), item) {
		@if(labels, fail("3.8", item.token.at, "The other labels must come last."), ())
		@if(positions && item.label == "" && item.rest != "labels", {
			fail("3.8", item.token.at, "A position cannot follow the remaining positions.")
		}, ())
		(positions || item.rest == "positions", item.rest == "labels" || item.rest == "others")
	})
	()
}

valid = (t : #Node, definition : Bool = #False()) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	at = t.token.at
	@if(not(definition) && t.form != "arrow" && t.form != "both" && not(arrays.is_empty(t.parameters)) && arrays.is_empty(t.arguments), {
		fail("4.2", at, "This generic type needs type arguments.")
	}, ())
	@if(not(arrays.is_empty(t.arguments)) && t.form != "named" && arrays.length(t.parameters) != arrays.length(t.arguments), {
		fail("4.2", at, "Wrong number of type arguments.")
	}, ())
	@if(t.form == "both" && not(overlaps(part(t, 0), part(t, 1))), fail("4.1", at, "The intersection has no values."), ())
	@if(t.form == "except" && not(unknown(part(t, 0)) || unknown(part(t, 1))) && fits(part(t, 0), part(t, 1)), {
		fail("4.1", at, "The difference has no values.")
	}, ())
	parameters.kinds(t, t.parameters, at)
	@if(t.form == "keys" && not(t.row), order(t.parts), ())
	@if(t.form == "arrow", {
		arrays.each(part(t, 0).parts, (item) {
			@if(options.is_some(item.fallback) && item.label == "" && item.parameter == "", {
				fail("4.16", item.token.at, "Only a named position or label can be optional.")
			}, ())
		})
	}, ())
	child = (item : #Node) { valid(item) }
	arrays.each(t.arguments, child)
	arrays.each(t.parts, child)
	arrays.each(t.needs, child)
}

// A function in the same block contributes the references of its body. Mark it
// on the path so that mutually recursive functions cannot repeat the search.
before = (x : #Node, indices : #Map[Int, Int], index : Int, path : List[Int]) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	@if(x.form == "quote", (), {
		@if({ x.form == "var" || x.form == "get" } && x.binding != 0, {
			options.each(maps.get(indices, x.binding), (i) {
				target = binding(x.binding)
				target.value
				|> (#Some(value) ? value.form == "function") {
					@if(lists.contains(path, x.binding), (), before(value, indices, index, #Cons(x.binding, path)))
				}
				 & (_ ? i >= index) { fail("3.11", x.token.at, "'" <> target.target.name <> "' is used before it has a value.") }
				 & (_) { () }
			})
		}, ())
		child = (item : #Node) { before(item, indices, index, path) }
		options.each(x.guard, child)
		options.each(x.fallback, child)
		arrays.each(x.parts, child)
	})
}

block = (x : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	groups.functions(x)
	indices = maps.from_array(arrays.choose(arrays.indexed(x.parts), ((i, s)) {
		@if(s.form == "bind", #Some((part(s, 0).id, i)), #None())
	}))
	arrays.each_indexed(x.parts, (i, s) {
		s.form
		|> ("define") { () }
		 & ("bind") { @if(part(s, 1).form == "function", (), before(part(s, 1), indices, i, #Nil())) }
		 & (_) { before(s, indices, i, #Nil()) }
	})
}

validate = (x : #Node) <- (defs : #Bindings, _ : #Fail[#Fault]) -> () {
	x.form
	|> (_ ? defs.invalid.has(x.id)) { () }
	 & ("define") {
		check_alias(x)
		valid(part(x, 0), #True())
	 }
	 & (_) {
		options.each(x.annotation, (t) { valid(t) })
		@if(x.form == "block", block(x), ())
		arrays.each(x.parts, validate)
		arrays.each(x.needs, validate)
		options.each(x.fallback, validate)
		options.each(x.guard, validate)
	 }
}

source = (branch : #Node, file : Int) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	args = part(branch, 0)
	@if(not(arrays.is_empty(branch.needs)) || options.is_some(args.guard) || arrays.length(args.parts) != 1, {
		fail("5.8", branch.token.at, "'to_source' must take one argument and need no services.")
	}, ())
	item = part(args, 0)
	id = item.annotation |> (#Some(t)) { t.binding } & (#None()) { item.binding }
	@if(id == 0 || binding(id).constructor == 0 || binding(id).target.token.at.file != file, {
		fail("5.8", item.token.at, "The constructor must be defined in this module.")
	}, ())
	@if(arrays.exists(item.parts, (p) { p.form != "var" || options.is_some(p.annotation) }), {
		fail("5.8", item.token.at, "'to_source' must accept every value of the type.")
	}, ())
	options.each(branch.annotation, (t) {
		@if(fits(t, named("String")), (), fail("5.8", branch.token.at, "'to_source' must return String."))
	})
}

// unit checks one resolved module, including its local source printer [5.8].
unit = (file : Int, u : #Unit) <- (defs : #Bindings, _ : #Fail[#Fault]) -> () {
	validate(u.body)
	id = lookup(u.scope, "to_source")
	@if(id == 0, (), {
		b = binding(id)
		at = b.target.token.at
		@if(at.file != file || defs.invalid.has(b.statement), (), {
			b.value
			|> (#Some(fn) ? fn.form == "function") { arrays.each(fn.parts, (branch) { source(branch, file) }) }
			 & (_) { fail("5.8", at, "'to_source' must be a function.") }
		})
	})
}
