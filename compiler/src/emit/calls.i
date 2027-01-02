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
	(#Jump, #Lend, #Lent, Code, Kind, Piece, Result, Value, give, hand, lend, number, word) = compiler/emit/code,
	compiler/emit/entries,
	compiler/emit/kinds,
	(location) = compiler/emit/literals,
	compiler/emit/records,
	(#Frame, #Generator, Expression, add, called, reserve, whole) = compiler/emit/storage,
	(#Fault) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(#Typing, inferred, none, specialized) = compiler/typing,
)

(
	call,
)

reference = (x : #Node) -> Bool { { x.form == "var" || x.form == "get" } && x.binding != 0 }

transfer = (f : #Frame, x : #Node, id : String, self : Piece, values : Array[Piece], free : Bool = #False()) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Result {
	site = location(x)
	number = @if(site == "", 0, {
		g.sites.put(#Cons(site, g.sites.get()))
		g.site_count()
	})
	add(f, #Jump(site = number, id = id, self = self, values = values, free = free, never = kinds.never(inferred(x))))
	""
}

// A function that is called where it stands becomes a part of its caller if each of its parameters has an argument.
apply = (expression : Expression, f : #Frame, x : #Node, fn : #Node, original : #Node, tail : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Result {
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
		closures.inline(expression, f, specialized(fn), subjects, kinds.kind(inferred(x)), tail)
	 }
}

invoke = (expression : Expression, f : #Frame, x : #Node, fn : #Node, original : #Node, args : arguments.#Arguments, last : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Result {
	t = options.map(callbacks.function(f, fn), entries.target)
	global = t
		|> (#Some(target) ? target.binding != 0 && target.binding == fn.binding && reference(fn)) { binding(target.binding).global != 0 }
		 & (_) { #False() }
	self = @if(global, "i_unit", give(expression(f, fn, #False())))
	keys = args.keys
	native = t |> (#Some(target) ? global && target.native != "") { binding(target.binding).value } & (_) { #None() }
	plain = options.flat_map(native, (value) { entries.plain(value, options.or_panic(t)) })
	// A C function with plain values calls nothing of i, so this one can wait for it. One that returns a counted value would
	// keep this one from returning a number. It is not called in its place either, because C functions do not call each other
	// without end.
	tail = last && options.is_none(plain) && not(f.result != "value" && options.is_some(native))
	places = options.flat_map(t, (target) { arguments.direct(target, keys) })
	count = arrays.length(keys.parts)
	positional = options.is_none(t) && not(tail) && count <= 4 && arrays.all(keys.parts, (p) { p.label == "" && p.rest == "single" })
	direct = options.is_some(places)
	id = t
		|> (#Some(target) ? not(direct) || options.is_none(native) || tail) {
			places
			|> (#Some(indices) ? options.is_none(args.origins)) { #Some(callbacks.entry(f, target, keys, indices)) }
			 & (#Some(_)) { #Some(callbacks.entry(f, target, none, arrays.of())) }
			 & (#None()) { #Some(target.any) }
		}
		 & (_) { #None() }
	plain
	|> (#Some((kinds, result)) ? direct) {
		lent(f, x, options.or_panic(t).native, kinds, result, arguments.evaluate(expression, f, original, args), options.or_panic(places))
	}
	 & (_) {
		values = @if(direct || positional, {
			items = arguments.evaluate(expression, f, original, args)
			arrays.fold(arrays.indexed(items), arrays.repeat[Piece]("0", 4), (before, (i, item)) {
				index = places |> (#Some(indices)) { arrays.at(indices, i) } & (#None()) { i }
				kind = t |> (#Some(target) ? direct) { arrays.at(target.kinds, index) } & (_) { "value" }
				// A function of i can borrow the argument. So a number that becomes a value needs a place that owns it.
				piece = @if(kind != "value", word(item, kind), {
					id |> (#Some(name)) { hand(whole(f, item), to = #Some((name, index))) } & (#None()) { hand(item) }
				})
				arrays.set(before, index, piece)
			})
		}, arrays.of(hand(expression(f, original, #False()), to = options.map(id, (name) { (name, 0) })), "0", "0", "0"))
		// listed writes the first arguments, each after a comma.
		listed = (count : Int) -> Code { arrays.flat_map(arrays.take(values, count), (v) { arrays.of(",", v) }) }
		t
		|> (#None() ? positional) {
			called(f, arrays.concat(arrays.of(arrays.of("i_apply" <> show(count) <> "(", self), listed(count), arrays.of(",i_keep_services(s))"))), location(x))
		}
		 & (#None() ? tail) { transfer(f, x, "((Function*)callee)->code->any", self, values) }
		 & (#None()) { called(f, arrays.of("i_call(", self, ",", arrays.at(values, 0), ",i_keep_services(s))"), location(x)) }
		 & (#Some(target) ? direct && not(tail) && options.is_some(native)) {
			// C functions take ownership of their arguments and borrow the
			// current services. No function value or adapter is needed.
			given = arrays.flat_map(arrays.take(values, arrays.length(target.layout.items)), (v) { arrays.of(v, ",") })
			code = arrays.concat(arrays.of(arrays.of(target.native <> "("), given, arrays.of("s)")))
			storage.temp(f, code, location(x), external = #True())
		 }
		 & (#Some(target)) {
			name = options.or_panic(id)
			free = target.free && direct
			@if(tail, transfer(f, x, name, self, values, free), {
				services = @if(free, "0", "i_keep_services(s)")
				code = arrays.concat(arrays.of(arrays.of(name <> "(", self), listed(4), arrays.of("," <> services <> ",0)")))
				called(f, code, location(x), name, @if(direct, target.result, "value"))
			})
		 }
	 }
}

// lent calls a C function that takes plain values and borrows the other arguments. What it returns can be a part of the first
// one that it borrows.
lent = (f : #Frame, x : #Node, name : String, kinds : Array[Kind], result : Kind, items : Array[Result], places : Array[Int]) <- (_ : #Generator, _ : #Modules) -> Result {
	given = arrays.fold(arrays.indexed(items), arrays.repeat[(Piece, Option[Value])](("", #None()), arrays.length(items)), (before, (i, item)) {
		index = arrays.at(places, i)
		kind = arrays.at(kinds, index)
		arrays.set(before, index, @if(kind != "value", (number(item, kind), #None()), {
			value = whole(f, item)
			(lend(value), #Some(value))
		}))
	})
	listed = arrays.skip(arrays.flat_map(given, ((piece, _)) -> Code { arrays.of(",", piece) }), 1)
	call = arrays.concat(arrays.of(arrays.of[Piece](name <> "("), listed, arrays.of[Piece](")")))
	@if(result == "value", {
		target = #Lent(index = reserve(f), of = options.or_panic(arrays.first(arrays.choose(given, ((_, value)) { value }))))
		add(f, #Lend(target = target, code = call, report = storage.missing <> storage.traced(location(x))))
		target
	}, {
		called(f, call, location(x), "", result)
	})
}

// call handles constant factories and constructor calls before ordinary calls.
call = (expression : Expression, f : #Frame, x : #Node, tail : Bool) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Result {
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
