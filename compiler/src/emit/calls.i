// SPDX-License-Identifier: GPL-3.0-or-later

// Select the entry and place arguments before emitting a call. For a tail
// call, move all arguments out of the frame before clearing the remaining
// slots. The successor takes ownership of the caller's service table [5.2].

(
	(#Bindings, binding) = compiler/bindings,
	compiler/construction,
	compiler/emit/arguments,
	compiler/emit/callbacks,
	compiler/emit/entries,
	(checked, location) = compiler/emit/literals,
	compiler/emit/records,
	(#Frame, #Generator, #Value, Expression, fixed, move) = compiler/emit/storage,
	(#Fault) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(#Typing, none) = compiler/typing,
)

(
	call,
)

reference = (x : #Node) -> Bool { { x.form == "var" || x.form == "get" } && x.binding != 0 }

// A temporary belongs to one expression on one path. On a successful
// transfer it is either empty or was never initialized. An argument or
// capture can still be live on another path. The failure exit checks all slots.
cleanup = (f : #Frame) -> String {
	n = f.slots.get()
	live = arrays.filter(arrays.init(n, storage.slot), (v) { not(f.transfers.has(v)) })
	@if(arrays.length(live) < n, storage.clear(live), "i_clear(v," <> show(n) <> ");")
}

transfer = (f : #Frame, x : #Node, id : String, self : String, values : Array[String]) <- (g : #Generator, _ : #Modules, _ : #Fail[#Fault]) -> #Value {
	site = location(x)
	@if(site == "", (), {
		g.sites.put(#Cons(site, g.sites.get()))
		f.code.add("sites=(sites<<32)|" <> show(g.site_count()) <> "u;\n")
	})
	params = arrays.map_indexed(values, (i, v) { ",p" <> show(i) <> "=" <> v })
	f.code.add("{I callee=" <> self <> strings.concat(params) <> ";\n" <> cleanup(f) <> "i_drop(self);\n")
	f.code.add("I_TAIL " <> id <> "(callee,p0,p1,p2,p3,s,sites);}\n")
	fixed("")
}

apply = (expression : Expression, f : #Frame, x : #Node, fn : #Node, original : #Node, tail : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> #Value {
	t = options.map(callbacks.function(f, fn), entries.target)
	global = t
		|> (#Some(target) ? target.binding != 0 && target.binding == fn.binding && reference(fn)) { binding(target.binding).global != 0 }
		 & (_) { #False() }
	self = @if(global, "i_unit", move(expression(f, fn, #False())))
	args = arguments.flatten(original)
	keys = args.keys
	places = options.flat_map(t, (target) { arguments.direct(target, keys) })
	count = arrays.length(keys.parts)
	positional = options.is_none(t) && not(tail) && count <= 4 && arrays.all(keys.parts, (p) { p.label == "" && p.rest == "single" })
	direct = options.is_some(places)
	values = @if(direct || positional, {
		items = arguments.evaluate(expression, f, original, args)
		arrays.fold(arrays.indexed(items), arrays.repeat[String]("0", 4), (before, (i, item)) {
			index = places |> (#Some(indices)) { arrays.at(indices, i) } & (#None()) { i }
			arrays.set(before, index, move(item))
		})
	}, arrays.of(move(expression(f, original, #False())), "0", "0", "0"))
	t
	|> (#None() ? positional) {
		actual = strings.concat(arrays.map(arrays.take(values, count), (v) { v <> "," }))
		checked(f, x, "i_apply" <> show(count) <> "(" <> self <> "," <> actual <> "i_keep_services(s))")
	}
	 & (#None() ? tail) { transfer(f, x, "((Function*)callee)->code->any", self, values) }
	 & (#None()) { checked(f, x, "i_call(" <> self <> "," <> arrays.at(values, 0) <> ",i_keep_services(s))") }
	 & (#Some(target) ? global && direct && not(tail) && target.native != "") {
		// C functions take ownership of their arguments and borrow the
		// current services. No function value or adapter is needed.
		actual = arrays.take(values, arrays.length(target.layout.items))
		call = target.native <> "(" <> strings.join(arrays.append(actual, arrays.of("s")), ",") <> ")"
		storage.temp(f, call, location(x), external = #True())
	 }
	 & (#Some(target)) {
		id = places
			|> (#Some(indices) ? options.is_none(args.origins)) { callbacks.entry(f, target, keys, indices) }
			 & (#Some(_)) { callbacks.entry(f, target, none, arrays.of()) }
			 & (#None()) { target.any }
		@if(tail, transfer(f, x, id, self, values), {
			services = @if(target.scalar && direct, "NULL", "i_keep_services(s)")
			checked(f, x, id <> "(" <> self <> "," <> strings.join(values, ",") <> "," <> services <> ",0)")
		})
	 }
}

// call handles constant factories and constructor calls before ordinary calls.
call = (expression : Expression, f : #Frame, x : #Node, tail : Bool) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> #Value {
	value = @if(g.selection.demand, construction.constant(x), #None())
	value
	|> (#Some(body)) { expression(f, body, #False()) }
	 & (#None()) {
		fn = construction.callee(x)
		keys = part(x, 1)
		@if(reference(fn) && binding(fn.binding).constructor != 0, records.make(expression, f, keys, fn.binding), {
			apply(expression, f, x, fn, keys, tail)
		})
	 }
}
