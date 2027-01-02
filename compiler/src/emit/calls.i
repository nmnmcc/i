// SPDX-License-Identifier: GPL-3.0-or-later

// Select the entry and place arguments before emitting a call. For a tail
// call, move all arguments out of the frame before clearing the remaining
// slots. The successor takes ownership of the caller's service table [5.2].

(
	(#Bindings, binding) = compiler/bindings,
	compiler/construction,
	compiler/emit/arguments,
	compiler/emit/callbacks,
	compiler/emit/closures,
	(#Jump, Code, Piece, Value, give, hand, lend, reader, reads) = compiler/emit/code,
	compiler/emit/entries,
	(checked, location) = compiler/emit/literals,
	compiler/emit/records,
	(#Frame, #Generator, Expression, add) = compiler/emit/storage,
	(#Fault) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(#Typing, none, specialized) = compiler/typing,
)

(
	call,
)

// The C functions that change their first argument in place if nothing else has it.
changing = arrays.of("i_p_array_push", "i_p_array_set")

reference = (x : #Node) -> Bool { { x.form == "var" || x.form == "get" } && x.binding != 0 }

transfer = (f : #Frame, x : #Node, id : String, self : Piece, values : Array[Piece]) <- (g : #Generator, _ : #Modules, _ : #Fail[#Fault]) -> Value {
	site = location(x)
	number = @if(site == "", 0, {
		g.sites.put(#Cons(site, g.sites.get()))
		g.site_count()
	})
	add(f, #Jump(site = number, id = id, self = self, values = values))
	""
}

// A function that is called where it stands becomes a part of its caller if each of its parameters has an argument.
apply = (expression : Expression, f : #Frame, x : #Node, fn : #Node, original : #Node, tail : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Value {
	args = arguments.flatten(original)
	given = @if(fn.form != "function", #None(), {
		t = entries.describe(specialized(fn))
		options.filter(arguments.direct(t, args.keys), (places) { arrays.length(places) == arrays.length(t.layout.items) })
	})
	given
	|> (#None()) { invoke(expression, f, x, fn, original, args, tail) }
	 & (#Some(places)) {
		values = arguments.evaluate(expression, f, original, args)
		subjects = arrays.init(arrays.length(places), (i) { arrays.at(values, options.or_panic(arrays.find_index(places, (k) { k == i }))) })
		closures.inline(expression, f, specialized(fn), subjects, tail)
	 }
}

invoke = (expression : Expression, f : #Frame, x : #Node, fn : #Node, original : #Node, args : arguments.#Arguments, tail : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Value {
	t = options.map(callbacks.function(f, fn), entries.target)
	global = t
		|> (#Some(target) ? target.binding != 0 && target.binding == fn.binding && reference(fn)) { binding(target.binding).global != 0 }
		 & (_) { #False() }
	self = @if(global, "i_unit", give(expression(f, fn, #False())))
	keys = args.keys
	places = options.flat_map(t, (target) { arguments.direct(target, keys) })
	count = arrays.length(keys.parts)
	positional = options.is_none(t) && not(tail) && count <= 4 && arrays.all(keys.parts, (p) { p.label == "" && p.rest == "single" })
	direct = options.is_some(places)
	native = t |> (#Some(target) ? direct && global) { reader(target.native) } & (_) { "" }
	id = t
		|> (#Some(target) ? native == "" || tail) {
			places
			|> (#Some(indices) ? options.is_none(args.origins)) { #Some(callbacks.entry(f, target, keys, indices)) }
			 & (#Some(_)) { #Some(callbacks.entry(f, target, none, arrays.of())) }
			 & (#None()) { #Some(target.any) }
		}
		 & (_) { #None() }
	values = @if(direct || positional, {
		items = arguments.evaluate(expression, f, original, args)
		arrays.fold(arrays.indexed(items), arrays.repeat[Piece]("0", 4), (before, (i, item)) {
			index = places |> (#Some(indices)) { arrays.at(indices, i) } & (#None()) { i }
			takes = native == "" || { index == 0 && arrays.contains(changing, native) }
			arrays.set(before, index, @if(reads(native, index), lend(item, native, index), @if(takes, hand(item, to = options.map(id, (name) { (name, index) })), give(item))))
		})
	}, arrays.of(hand(expression(f, original, #False()), to = options.map(id, (name) { (name, 0) })), "0", "0", "0"))
	// listed writes the first arguments, each after a comma.
	listed = (count : Int) -> Code { arrays.flat_map(arrays.take(values, count), (v) { arrays.of(",", v) }) }
	t
	|> (#None() ? positional) {
		checked(f, x, arrays.concat(arrays.of(arrays.of("i_apply" <> show(count) <> "(", self), listed(count), arrays.of(",i_keep_services(s))"))))
	}
	 & (#None() ? tail) { transfer(f, x, "((Function*)callee)->code->any", self, values) }
	 & (#None()) { checked(f, x, arrays.of("i_call(", self, ",", arrays.at(values, 0), ",i_keep_services(s))")) }
	 & (#Some(target) ? global && direct && not(tail) && target.native != "") {
		// C functions take ownership of their arguments and borrow the
		// current services. No function value or adapter is needed.
		given = arrays.flat_map(arrays.take(values, arrays.length(target.layout.items)), (v) { arrays.of(v, ",") })
		code = arrays.concat(arrays.of(arrays.of(native <> "("), given, arrays.of("s)")))
		storage.temp(f, code, location(x), external = #True())
	 }
	 & (#Some(target)) {
		name = options.or_panic(id)
		@if(tail, transfer(f, x, name, self, values), {
			services = @if(target.scalar && direct, "NULL", "i_keep_services(s)")
			checked(f, x, arrays.concat(arrays.of(arrays.of(name <> "(", self), listed(4), arrays.of("," <> services <> ",0)"))))
		})
	 }
}

// call handles constant factories and constructor calls before ordinary calls.
call = (expression : Expression, f : #Frame, x : #Node, tail : Bool) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Value {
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
