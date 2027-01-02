// SPDX-License-Identifier: GPL-3.0-or-later

// Capture by value. A local function is built on first use, when the values
// it needs are available [3.11]. Only a cycle of captures needs a cell.

(
	(#Bindings, binding) = compiler/bindings,
	(borrow, parameters) = compiler/emit/borrowing,
	compiler/emit/callbacks,
	(#Arm, #Arms, #Assign, #Boxed, #Captured, #Do, #Function, #Self, #Slot, #Test, Place, Step, Value, give, read, write) = compiler/emit/code,
	compiler/emit/entries,
	(settle) = compiler/emit/ownership,
	compiler/emit/patterns,
	(#Frame, #Generator, Expression, add, buffer, fields, frame, fresh, global, reserve, temp, within) = compiler/emit/storage,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(cell) = compiler/tables,
	(#Typing, known, none, specialized) = compiler/typing,
)

(
	lookup,
	prepare,
	closure,
	inline,
	variants,
	finish,
)

owns = (f : #Frame, owner : Int) -> Bool { owner == f.fn.id || lists.exists(f.inside, (id) { id == owner }) }

// lookup finds a borrowed value. Constants need no place in the environment.
lookup = (expression : Expression, f : #Frame, id : Int) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Value {
	b = binding(id)
	fn = options.default_value(b.value, none)
	@if(b.global != 0, global(id), {
		@if(known(f.fn) && fn.id == f.fn.id && not(g.forward.has(id)), #Self(), {
			f.bindings.find(id)
			|> (#Some(v)) { v }
			 & (#None() ? owns(f, b.owner) && fn.form == "function") {
				@if(g.active.has(id), {
					g.forward.put(id, ())
					cell = temp(f, arrays.of("i_cell(i_unit)"))
					patterns.bind(f, id, cell)
					cell
				}, {
					g.active.put(id, ())
					value = closure(expression, f, fn, #False())
					g.active.remove(id)
					@if(g.forward.has(id), {
						f.bindings.get(id)
						|> (_ : String) { panic("A cell is not a constant.") }
						 & (cell) {
							add(f, #Assign(target = #Boxed(cell = cell), value = give(value)))
							cell
						 }
					}, {
						patterns.bind(f, id, value)
						value
					})
				})
			 }
			 & (#None()) {
				parent = f.outer
					|> (#Some(outer)) { outer }
					 & (#None()) { fail("3.11", b.target.token.at, "'" <> b.target.name <> "' is used before its definition.") }
				lookup(expression, parent, id)
				|> (code : String) { code }
				 & (outer) {
					before = f.captures.get()
					capture = #Captured(index = lists.length(before))
					f.captures.put(#Cons(outer, before))
					patterns.bind(f, id, capture)
					capture
				 }
			 }
		})
	})
}

// prepare makes local closures before the statement that first uses them,
// even when the first reference in that statement is in a conditional arm.
prepare = (expression : Expression, f : #Frame, block : #Node, x : #Node) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> () {
	@if(x.id != 0 && not(g.selection.live.has(x.id)), (), {
		@if(x.form == "var" && x.binding != 0, {
			b = binding(x.binding)
			fn = options.default_value(b.value, none)
			@if(owns(f, b.owner) && fn.form == "function" && arrays.exists(block.parts, (s) { s.form == "bind" && part(s, 0).id == x.binding }), {
				_ = lookup(expression, f, x.binding)
				()
			}, ())
		}, {
			child = (n : #Node) { prepare(expression, f, block, n) }
			options.each(x.guard, child)
			options.each(x.fallback, child)
			arrays.each(@if(x.form == "function", specialized(x).parts, x.parts), child)
		})
	})
}

// branches writes the branches of a function into a frame. 'enter' matches the arguments of one. Without a place for the
// result, the branches end the function.
branches = (expression : Expression, body : #Frame, fn : #Node, result : Option[Place], enter : (#Frame, #Node, String, Bool) <- (#Generator, #Bindings, #Typing, #Modules, #Fail[#Fault]) -> ()) <- (_ : #Generator, _ : #Bindings, pass : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> () {
	count = arrays.length(fn.parts)
	first = body.slots.get()
	high = cell(first)
	arms = arrays.map_indexed(fn.parts, (i, branch) {
		f = #Frame(..body, branch = branch)
		f.slots.put(first)
		keys = part(branch, 0)
		miss = @if(i + 1 < count, fresh("next"), "invalid")
		certain = { count == 1 && options.is_none(keys.guard) } || { i == count - 1 && pass.exhaustive.has(keys.id) }
		steps = within(f, () {
			enter(f, keys, miss, certain)
			options.each(keys.guard, (x) { add(f, #Test(code = arrays.of(read(expression(f, x, #False())), "!=i_true"), miss = miss)) })
			value = expression(f, part(branch, 1), options.is_none(result))
			options.each(result, (place) { add(f, #Assign(target = place, value = give(value))) })
		})
		high.put(math.max(high.get(), f.slots.get()))
		#Arm(steps = steps, miss = miss)
	})
	body.slots.put(high.get())
	add(body, #Arms(arms = arms, first = first, done = fresh("done")))
}

// inline writes a function as a part of its caller, which calls it where it stands, such as the branches of a match.
inline = (expression : Expression, f : #Frame, fn : #Node, subjects : Array[Value], tail : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Value {
	result = @if(tail, #None(), #Some(#Slot(index = reserve(f))))
	inner = #Frame(..f, inside = #Cons(fn.id, f.inside))
	branches(expression, inner, fn, result, (b, keys, miss, certain) { patterns.items(expression, b, keys, fields(keys), subjects, miss, certain) })
	result |> (#Some(place)) { place } & (#None()) { "" }
}

body = (expression : Expression, outer : #Frame, fn : #Node, t : storage.#Target, variant : Option[storage.#Variant]) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Array[Value] {
	callbacks = variant |> (#Some(v)) { v.callbacks } & (#None()) { maps.empty[Int, #Node]() }
	f = #Frame(..frame(#Some(outer), fn), callbacks = callbacks)
	arguments = @if(known(t.keys), arrays.length(t.layout.items), 1)
	given = arrays.init(reserve(f, arguments) + arguments, (i) -> Value { #Slot(index = i) })
	branches(expression, f, fn, #None(), (b, keys, miss, certain) {
		@if(known(t.keys), patterns.items(expression, b, keys, fields(keys), given, miss, certain), {
			patterns.match(expression, b, keys, #Slot(index = 0), miss, t.names, certain)
		})
	})
	slots = f.slots.get()
	captures = lists.to_array(lists.reverse(f.captures.get()))
	count = arrays.length(captures)
	steps = settle(lists.to_array(lists.reverse(f.steps.get())), slots)
	(id, open) = variant
		|> (#Some(v)) { (v.id, #False()) }
		 & (#None()) {
			entries.adapter(t, count)
			(t.id, entries.open(t))
		 }
	function = #Function(id = id, name = t.name, arguments = arguments, slots = slots, steps = steps, open = open, closure = count != 0)
	g.functions.put(#Cons(function, g.functions.get()))
	captures
}

// finish writes the functions once all of them are known. It returns the steps that start the program, which call them.
finish = (start : Array[Step], slots : Int) <- (g : #Generator) -> Array[Step] {
	functions = lists.to_array(lists.reverse(g.functions.get()))
	all = parameters(functions)
	out = g.bodies.add
	arrays.each(functions, (f) {
		own = arrays.filter(arrays.range(0, f.arguments), (i) { not(all.borrowed((f.id, i))) })
		text = buffer()
		left = write(borrow(f, all), own, f.slots, f.closure, text.add)
		entries.begin(f.id)
		options.each(arrays.last(left), (last) {
			given = arrays.init(f.arguments, (i) { @if(arrays.contains(own, i), "a" <> show(i) <> ",", "0,") })
			out("I v[" <> show(last + 1) <> "]={" <> strings.concat(arrays.take(given, last + 1)) <> @if(last < f.arguments, "", "0") <> "};\n")
		})
		out("if(I_UNLIKELY(i_asked)&&!i_answer())goto failed;\n")
		out(text.text())
		out("invalid:i_panic(\"No matching pattern in " <> f.name <> ".\");\nfailed:;\n")
		arrays.each(arrays.reverse(left), (i) { out("i_abandoned(v[" <> show(i) <> "]);\n") })
		out(@if(f.closure, "i_abandoned(self);\n", "") <> "i_abandoned((I)s);trace_tail(sites);return 0;\n}\n")
	})
	borrow(#Function(id = "start", name = "start", arguments = 0, slots = slots, steps = settle(start, slots), open = #True(), closure = #False()), all)
}

// variants drains the work list. Each body can call other functions
// with a known argument, including itself.
variants = (expression : Expression, outer : #Frame) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> () {
	g.pending.get()
	|> (#Nil()) { () }
	 & (#Cons(v, rest)) {
		g.pending.put(rest)
		@if(v.target.native == "", {
			fn = specialized(options.or_panic(binding(v.target.binding).value))
			_ = body(expression, outer, fn, v.target, #Some(v))
			()
		}, entries.wrapper(v.target, v.target.native))
		variants(expression, outer)
	 }
}

// closure writes the entry and its body, then constructs a value in the
// enclosing frame when the function is local.
closure = (expression : Expression, outer : #Frame, original : #Node, top : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Value {
	fn = specialized(original)
	t = entries.target(fn)
	captures = @if(top && callbacks.deferred(t), arrays.of(), body(expression, outer, fn, t, #None()))
	count = arrays.length(captures)
	@if(top, {
		@if(count != 0, panic("A top-level function has local captures."), "")
	}, {
		value = entries.value(t, count)
		@if(count == 0, value, {
			result = temp(outer, arrays.of(value))
			arrays.each_indexed(captures, (i, v) {
				add(outer, #Do(code = arrays.of("I_CAPTURED(", read(result), "," <> show(i) <> ")=", give(v), ";\n")))
			})
			result
		})
	})
}
