// SPDX-License-Identifier: GPL-3.0-or-later

// A branch can be checked against more than one input [4.9]. A copy owns its
// local names and expression types. It shares definitions from enclosing scopes.

(
	(#Binding, #Bindings, binding) = compiler/bindings,
	compiler/groups,
	(#Node, part) = compiler/syntax,
	compiler/tables,
)

(
	copy,
)

// copy gives the expressions and binding sites of one branch fresh identities.
copy = (branch : #Node) <- (defs : #Bindings) -> #Node {
	ids = tables.table[Int, Int]()
	reserve = (x : #Node) -> () {
		@if(x.form == "define", (), {
			@if(x.id == 0, (), ids.put(x.id, defs.fresh()))
			arrays.each(x.parts, reserve)
			arrays.each(x.needs, reserve)
			options.each(x.guard, reserve)
			options.each(x.fallback, reserve)
		})
	}
	reserve(branch)
	redirect = (id : Int) { @if(id == 0, 0, options.default_value(ids.find(id), id)) }
	duplicate = (x : #Node) -> #Node {
		@if(x.form == "define", x, {
			value = #Node(
				..x,
				id       = redirect(x.id),
				binding  = redirect(x.binding),
				parts    = arrays.map(x.parts, duplicate),
				needs    = arrays.map(x.needs, duplicate),
				guard    = options.map(x.guard, duplicate),
				fallback = options.map(x.fallback, duplicate),
			)
			@if(x.form == "var" && x.binding == 0 && defs.definitions.has(x.id), {
				b = binding(x.id)
				defs.definitions.put(value.id, #Binding(..b, target = value, owner = redirect(b.owner), value = #None()))
				@if(defs.used.has(x.id), defs.used.put(value.id, ()), ())
			}, ())
			@if(x.form == "bind", bindings.update(part(value, 0), #Some(part(value, 1))), ())
			@if(x.form == "block", groups.functions(value), ())
			value
		})
	}
	duplicate(branch)
}
