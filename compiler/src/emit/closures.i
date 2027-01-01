// SPDX-License-Identifier: GPL-3.0-or-later

// Capture by value. A local function is built on first use, when the values
// it needs are available [3.11]. Only a cycle of captures needs a cell.

(
	(#Bindings, binding) = compiler/bindings,
	compiler/emit/entries,
	compiler/emit/patterns,
	(#Frame, #Generator, #Value, Expression, fields, fixed, frame, fresh, global, move, slot, stored, temp) = compiler/emit/storage,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(#Typing, known, none, specialized) = compiler/typing,
)

(
	lookup,
	prepare,
	closure,
)

// lookup finds a borrowed value. Constants need no place in the environment.
lookup = (expression : Expression, f : #Frame, id : Int) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> #Value {
	b = binding(id)
	fn = options.default_value(b.value, none)
	@if(b.global != 0, global(id), {
		@if(known(f.fn) && fn.id == f.fn.id && not(g.forward.has(id)), stored("self"), {
			f.bindings.find(id)
			|> (#Some(v)) { v }
			 & (#None() ? b.owner == f.fn.id && fn.form == "function") {
				@if(g.active.has(id), {
					g.forward.put(id, ())
					cell = temp(f, "i_cell(i_unit)")
					patterns.bind(f, id, cell)
					cell
				}, {
					g.active.put(id, ())
					value = closure(expression, f, fn, #False())
					g.active.remove(id)
					@if(g.forward.has(id), {
						cell = f.bindings.get(id)
						f.code.add("((Cell*)" <> cell.code <> ")->value=" <> move(value) <> ";\n")
						cell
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
				outer = lookup(expression, parent, id)
				@if(outer.constant, outer, {
					before = f.captures.get()
					capture = stored("I_CAPTURED(self," <> show(lists.length(before)) <> ")")
					f.captures.put(#Cons(outer.code, before))
					patterns.bind(f, id, capture)
					capture
				})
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
			@if(b.owner == f.fn.id && fn.form == "function" && arrays.exists(block.parts, (s) { s.form == "bind" && part(s, 0).id == x.binding }), {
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

branches = (expression : Expression, body : #Frame, t : storage.#Target, arguments : Int) <- (_ : #Generator, _ : #Bindings, pass : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Int {
	fn = body.fn
	count = arrays.length(fn.parts)
	arrays.fold(arrays.indexed(fn.parts), arguments, (high : Int, (i, branch)) {
		f = #Frame(..body, branch = branch)
		f.slots.put(arguments)
		keys = part(branch, 0)
		miss = fresh("next")
		certain = { count == 1 && options.is_none(keys.guard) } || { i == count - 1 && pass.exhaustive.has(keys.id) }
		@if(known(t.keys), patterns.items(expression, f, keys, fields(keys), 0, miss, certain), {
			patterns.match(expression, f, keys, stored(slot(0)), miss, t.names, certain)
		})
		options.each(keys.guard, (x) {
			guard = expression(f, x, #False())
			f.code.add("if(" <> guard.code <> "!=i_true)goto " <> miss <> ";\n")
		})
		_ = expression(f, part(branch, 1), #True())
		f.code.add(miss <> ":;\n")
		// A miss retains the arguments. The next branch reuses the slots
		// occupied by the temporaries of the failed branch.
		slots = f.slots.get()
		@if(i + 1 < count && slots > arguments, {
			start = show(arguments)
			n = show(slots - arguments)
			f.code.add("i_clear(v+" <> start <> "," <> n <> ");memset(v+" <> start <> ",0,sizeof(I)*" <> n <> ");\n")
		}, ())
		@if(slots > high, slots, high)
	})
}

// closure writes the entry and its body, then constructs a value in the
// enclosing frame when the function is local.
closure = (expression : Expression, outer : #Frame, original : #Node, top : Bool) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> #Value {
	fn = specialized(original)
	f = frame(#Some(outer), fn)
	t = entries.target(fn)
	arguments = @if(known(t.keys), arrays.length(t.layout.items), 1)
	slots = branches(expression, f, t, arguments)
	captures = lists.to_array(lists.reverse(f.captures.get()))
	count = arrays.length(captures)
	entries.entry(t, count)
	out = g.bodies.add
	out("I v[" <> show(slots + 1) <> "]={")
	out(strings.concat(arrays.init(arguments, (i) { "a" <> show(i) <> "," })))
	out("0},result=0;\nif(I_UNLIKELY(i_asked)&&!i_answer())goto failed;\n")
	out(f.code.text())
	out("invalid:i_panic(\"No matching pattern in " <> t.name <> ".\");\nfailed:;\ni_clear(v," <> show(slots) <> ");i_drop(self);\n")
	out("if(!result)trace_tail(sites);\ni_drop_services(s);return result;\n}\n")
	@if(top, {
		@if(count != 0, panic("A top-level function has local captures."), fixed(""))
	}, {
		value = entries.value(t, count)
		@if(count == 0, fixed(value), {
			result = temp(outer, value)
			arrays.each_indexed(captures, (i, code) {
				outer.code.add("I_CAPTURED(" <> result.code <> "," <> show(i) <> ")=i_keep(" <> code <> ");\n")
			})
			result
		})
	})
}
