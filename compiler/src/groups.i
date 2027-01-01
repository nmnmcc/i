// SPDX-License-Identifier: GPL-3.0-or-later

// Recursive types and inferred functions form separate dependency graphs in each block.
// A written function signature cuts an inference edge [4.11].

(
	(#Bindings, binding) = compiler/bindings,
	(#Fault, fail) = compiler/faults,
	compiler/parameters,
	(#Node, part) = compiler/syntax,
	(#Table, cell, counter, table) = compiler/tables,
)

(
	components,
	types,
	functions,
)

// components finds the strongly connected components with Tarjan's algorithm.
// Keep singletons only when they refer to themselves. A missing key is outside this block.
components = (graph : #Map[Int, Array[Int]]) -> Array[Array[Int]] {
	next = counter()
	index = table[Int, Int]()
	active = table[Int, ()]()
	stack = cell[List[Int]](#Nil())
	coroutines.collect((emit : (Array[Int]) -> ()) {
		pop = (root : Int, items : List[Int]) -> List[Int] {
			stack.get()
			|> (#Nil()) { panic("Empty component stack.") }
			 & (#Cons(id, rest)) {
				stack.put(rest)
				active.remove(id)
				all = #Cons(id, items)
				@if(id == root, lists.reverse(all), pop(root, all))
			 }
		}
		visit = (id : Int) -> Int {
			start = next()
			index.put(id, start)
			active.put(id, ())
			stack.put(#Cons(id, stack.get()))
			edges = options.or_panic(maps.get(graph, id))
			low = arrays.fold(edges, start, (before, target) {
				candidate = index.find(target)
					|> (#Some(n)) { @if(active.has(target), n, before) }
					 & (#None()) { @if(maps.contains_key(graph, target), visit(target), before) }
				@if(candidate < before, candidate, before)
			})
			@if(low == start, {
				group = lists.to_array(pop(id, #Nil()))
				@if(arrays.length(group) > 1 || arrays.contains(edges, id), emit(group), ())
			}, ())
			low
		}
		arrays.each(maps.keys(graph), (id) {
			@if(index.has(id), (), {
				_ = visit(id)
				()
			})
		})
	})
}

references = (value : #Node, type : Bool) -> Array[Int] {
	coroutines.collect((emit : (Int) -> ()) {
		walk = (x : #Node) -> () {
			@if(x.binding != 0 && x.form == @if(type, "named", "var"), emit(x.binding), ())
			@if(type, {
				arrays.each(x.arguments, walk)
				arrays.each(x.needs, walk)
			}, ())
			options.each(x.guard, walk)
			options.each(x.fallback, walk)
			arrays.each(x.parts, walk)
		}
		walk(value)
	})
}

record = (edges : Array[(Int, Array[Int])], groups : #Table[Int, Array[Int]]) -> () {
	arrays.each(components(maps.from_array(edges)), (group) {
		arrays.each(group, (id) { groups.put(id, group) })
	})
}

same_group = (root : Int, target : Int) <- (defs : #Bindings) -> Bool {
	defs.groups.find(target) |> (#Some(group)) { arrays.at(group, 0) == root } & (#None()) { #False() }
}

through = (arg : #Node, i : Int, params : Array[String]) -> Bool {
	@if(arg.row && arrays.length(arg.parts) == 1 && i < arrays.length(params), {
		item = part(arg, 0)
		item.rest == "positions" && item.form == "named" && item.name == arrays.at(params, i)
	}, #False())
}

recursion = (root : Int, params : Array[String], t : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	@if(t.form == "named" && t.binding != 0 && same_group(root, t.binding), {
		arrays.each_indexed(t.arguments, (i, arg) {
			plain = arg.form == "named" && arg.binding == 0 && arrays.contains(params, arg.name)
			@if(not(plain) && not(through(arg, i, params)) && parameters.mentions(arg, params), {
				fail("4.2", arg.token.at, "A recursive type argument cannot grow.")
			}, ())
		})
	}, ())
	check = (child : #Node) { recursion(root, params, child) }
	arrays.each(t.parts, check)
	arrays.each(t.needs, check)
	arrays.each(t.arguments, check)
}

// types checks the arguments on every recursive edge, including those in service types.
types = (block : #Node) <- (defs : #Bindings, _ : #Fail[#Fault]) -> () {
	types = arrays.filter(block.parts, (s) { s.form == "define" && not(defs.invalid.has(s.id)) })
	edges = arrays.map(types, (s) { (s.id, references(part(s, 0), #True())) })
	record(edges, defs.groups)
	arrays.each(types, (s) {
		options.each(defs.groups.find(s.id), (group) {
			body = part(s, 0)
			recursion(arrays.at(group, 0), body.parameters, body)
		})
	})
}

// functions records the groups that require repeated inference.
functions = (block : #Node) <- (defs : #Bindings) -> () {
	edges = arrays.choose(block.parts, (s) {
		@if(s.form == "bind" && part(s, 1).form == "function", {
			target = part(s, 0)
			@if(target.form == "var" && options.is_none(target.annotation) && not(strings.starts_with(target.name, "_")), {
				#Some((target.id, references(options.or_panic(binding(target.id).value), #False())))
			}, #None())
		}, #None())
	})
	record(edges, defs.groups)
}
