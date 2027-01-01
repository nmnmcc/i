// SPDX-License-Identifier: GPL-3.0-or-later

// Select the executable part of a program [5.1, 5.2, 5.8]. A use of a function
// as data needs an address. A direct call can need just the code. Both uses
// make the body reachable. Keep these decisions separate from the syntax so
// that compiling a macro cannot affect the selection for the next program.

(
	(#Binding, #Bindings, binding, lookup) = compiler/bindings,
	compiler/construction,
	(#Fault, fail_here) = compiler/faults,
	(#Module, #Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(#Table, cell, dense, table) = compiler/tables,
	(expand) = compiler/types,
	(#Typing, inferred, specialized) = compiler/typing,
)

(
	#Selection(..),
	select,
	included,
	statements,
)

// A #Selection includes the two entry points, names whose values escape, calls
// with a known target and the serialization functions for reachable constructors.
// The main number is zero for the evaluation of a compile-time expression.
#Selection = (
	main      = Int,
	run       = Int,
	demand    = Bool,
	live      = #Table[Int, ()],
	addressed = #Table[Int, ()],
	sources   = #Table[Int, Int],
	constants = #Table[Int, ()],
	read      = #Table[Int, ()],
	calls     = #State[List[(#Node, #Node)]],
)

#Search = (
	selection = #Selection,
	bindings  = #Table[Int, #Node],
	providers = #Table[Int, List[#Node]],
)

// included asks whether a binding or any part of its pattern is reachable.
included = (p : #Selection, s : #Node) -> Bool {
	s.form == "bind" && { p.live.has(s.id) || p.live.has(part(s, 0).id) }
}

// statements lists the definitions and statements in initialization order.
statements = () <- (defs : #Bindings, _ : #Modules) -> Array[(#Module, #Node)] {
	arrays.flat_map(modules.order(), (m) {
		u = defs.units.get(m.id)
		@if(u.state == "declared", arrays.of(), arrays.map(u.body.parts, (s) { (m, s) }))
	})
}

source_functions = (p : #Selection) <- (defs : #Bindings, _ : #Modules, _ : #Typing) -> () {
	arrays.each(modules.order(), (m) {
		unit = defs.units.get(m.id)
		id = lookup(unit.scope, "to_source")
		@if(unit.state != "declared" && id != 0 && binding(id).target.token.at.file == m.id, {
			options.each(binding(id).value, (fn) {
				arrays.each(specialized(fn).parts, (b) {
					@if(b.form == "branch" && not(arrays.is_empty(part(b, 0).parts)), {
						x = part(part(b, 0), 0)
						t = options.default_value(x.annotation, x)
						@if(t.binding != 0 && binding(t.binding).constructor != 0, {
							p.sources.put(binding(t.binding).constructor, id)
						}, ())
					}, ())
				})
			})
		}, ())
	})
}

definition = (b : #Binding) <- (search : #Search, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> () {
	s = search.selection
	@if(b.constructor == 0, (), options.each(s.sources.find(b.constructor), (id) { visit(binding(id).target, #True()) }))
	@if(b.global != 0 && b.statement != 0, options.each(search.bindings.find(b.statement), (owner) {
		@if(part(owner, 0).id == b.target.id, (), visit(owner, #False()))
	}), ())
	options.each(b.value, (v) { visit(v, #False()) })
}

// A use inside a callback can make an earlier provider necessary. Defer only
// constructions with no effects. A cycle of providers with no readers vanishes.
needs = (branch : #Node) <- (search : #Search, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> () {
	read = search.selection.read
	arrays.each(branch.needs, (need) {
		@if(strings.starts_with(need.name, "_"), (), {
			t = expand(options.or_panic(need.annotation))
			key = binding(t.binding).constructor
			@if(read.has(key), (), {
				read.put(key, ())
				options.each(search.providers.find(key), (items) {
					arrays.each(lists.to_array(lists.reverse(items)), (item) { visit(item, #False()) })
				})
			})
		})
	})
}

provision = (x : #Node) <- (search : #Search, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> () {
	given = part(x, 1)
	t = expand(inferred(given))
	p = search.selection
	@if(given.id != 0, p.live.put(given.id, ()), ())
	arrays.each_indexed(given.parts, (i, item) {
		key = binding(expand(part(t, i)).binding).constructor
		@if(p.read.has(key) || not(construction.skippable(item)), visit(item, #False()), {
			before = options.default_value(search.providers.find(key), #Nil())
			search.providers.put(key, #Cons(item, before))
		})
	})
	visit(part(x, 0), #False())
}

call = (x : #Node) <- (search : #Search, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> Bool {
	p = search.selection
	replacement = @if(p.demand, construction.constant(x), #None())
	replacement
	|> (#Some(value)) {
		visit(value, #False())
		#True()
	}
	 & (#None()) {
		fn = construction.callee(x)
		@if(fn.form == "var" || fn.form == "get", {
			construction.fixed_function(fn)
			|> (#None()) { #False() }
			 & (#Some(value)) {
				args = part(x, 1)
				@if(value.form == "define", (), p.calls.put(#Cons((value, args), p.calls.get())))
				visit(binding(fn.binding).target, #False())
				visit(args, #False())
				#True()
			 }
		}, #False())
	 }
}

visit = (x : #Node, address : Bool) <- (search : #Search, defs : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> () {
	p = search.selection
	@if(address && x.id != 0, p.addressed.put(x.id, ()), ())
	@if(x.id != 0 && p.live.has(x.id), (), {
		@if(x.id != 0, p.live.put(x.id, ()), ())
		@if(x.form == "var" || x.form == "define", options.each(defs.definitions.find(x.id), definition), ())
		@if(p.demand && x.form == "branch", needs(x), ())
		x.form
		|> ("bind" ? p.demand && construction.local_function(x)) { () }
		 & ("provide" ? p.demand && construction.positional(part(x, 1))) { provision(x) }
		 & ("call" ? call(x)) { () }
		 & (_) {
			@if({ x.form == "var" || x.form == "get" } && x.binding != 0, visit(binding(x.binding).target, #True()), ())
			child = (n : #Node) { visit(n, #False()) }
			options.each(x.guard, child)
			options.each(x.fallback, child)
			items = @if(x.form == "function", specialized(x).parts, x.parts)
			arrays.each(items, child)
		 }
	})
}

roots = (all : Array[(#Module, #Node)]) <- (search : #Search, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> () {
	arrays.each(all, ((m, s)) {
		@if(s.form == "bind" && not(search.selection.constants.has(part(s, 0).id)), {
			x = part(s, 0)
			v = part(s, 1)
			named = x.form == "var" && not(strings.starts_with(x.name, "_"))
			pure = v.form == "function" || v.form == "foreign" || strings.starts_with(m.path, "std/")
			@if(named && pure, (), visit(s, #False()))
		}, ())
	})
}

// select walks the dependencies of the entry points. Only the native emitter
// of an ordinary program discards unused services and folds constant calls.
select = (demand : Bool, evaluation : Option[#Node] = #None()) <- (defs : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Selection {
	entry = modules.find("std/$runner") |> (#None()) { modules.main() } & (runner) { runner }
	main = entry |> (#Some(m)) { lookup(defs.units.get(m.id).scope, "main") } & (#None()) { 0 }
	host = options.or_panic(modules.find("std/host"))
	run = lookup(defs.units.get(host.id).scope, @if(options.is_some(evaluation), "expand", "run"))
	@if(main == 0 && options.is_none(evaluation), fail_here("5.1", "No 'main' function."), ())
	@if(run == 0, fail_here("5.1", "Missing std/host.run."), ())
	p = #Selection(
		main      = main,
		run       = run,
		demand    = demand,
		live      = dense(),
		addressed = dense(),
		sources   = dense(),
		constants = dense(),
		read      = dense(),
		calls     = cell(#Nil()),
	)
	search = #Search(selection = p, bindings = table(), providers = table())
	all = statements()
	arrays.each(all, ((_, s)) {
		@if(s.form == "bind", {
			search.bindings.put(s.id, s)
			x = part(s, 0)
			v = part(s, 1)
			@if(x.form == "var" && defs.definitions.has(x.id) && v.form != "function" && s.point == 0 && construction.kind(v, #True()) == "constant", p.constants.put(x.id, ()), ())
		}, ())
	})
	source_functions(p)
	walk = () <- (_ : #Search) {
		visit(binding(run).target, #False())
		evaluation
		|> (#Some(x)) { visit(x, #False()) }
		 & (#None()) {
			visit(binding(main).target, #True())
			roots(all)
		 }
	}
	walk() <- (search)
	arrays.each(bindings.globals(), (id) {
		b = binding(id)
		@if(b.constructor != 0 && not(p.live.has(id)), p.sources.remove(b.constructor), ())
	})
	p
}
