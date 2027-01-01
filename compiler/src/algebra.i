// SPDX-License-Identifier: GPL-3.0-or-later

// Structural subtyping, type operations and the constraints of a generic call [4.3, 4.10].
// Comparing function types may instantiate a generic function. In turn the arguments of a
// generic call can themselves be overloaded functions.

(
	(#Bindings, binding) = compiler/bindings,
	(#Fault, fail) = compiler/faults,
	(#Node, part, synthetic) = compiler/syntax,
	(substitute) = compiler/syntax/changes,
	(cell) = compiler/tables,
	(alias, arrow, atom, base, combine, constructor, describe, equal, expand, extra, field, key, keys, named, reference, structure, unknown) = compiler/types,
	compiler/types/finite,
	compiler/types/placements,
	compiler/types/witnesses,
)

(
	fits,
	overlaps,
	empty,
	subset,
	unite,
	need,
	domain,
	place,
	#Arguments(..),
	arguments,
	replace,
	variance,
	receive,
	solve,
	instantiate,
)

Pair = (#Node, #Node)

// A comparison of named types can recur after looking through an alias. Answers
// obtained under a recursive assumption are valid only on the current path.
#Proof = (
	path        = List[Pair],
	answers     = #State[List[(Pair, Bool)]],
	assumptions = #State[Int],
)

proof = () -> #Proof { #Proof(path = #Nil(), answers = cell(#Nil()), assumptions = cell(0)) }

matches = (pair : Pair, a : #Node, b : #Node) -> Bool { equal(a, pair.0) && equal(b, pair.1) }

relation = (a : #Node, b : #Node, p : #Proof, overlap : Bool) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	pair = a.form == "named" && b.form == "named"
	a.form
	|> (_ ? a.form == "hole" || b.form == "hole" || atom(a, "?") || atom(b, "?")) { #True() }
	 & (_ ? a.binding == b.binding && plain_reference(a) && plain_reference(b)) { #True() }
	 & (_ ? atom(a, "Never")) { not(overlap) }
	 & (_ ? atom(b, "Never")) { #False() }
	 & (_ ? atom(b, "Any") || { overlap && atom(a, "Any") }) { #True() }
	 & (_ ? pair && lists.exists(p.path, (item) { matches(item, a, b) })) {
		p.assumptions.put(p.assumptions.get() + 1)
		#True()
	 }
	 & (_) {
		next = #Proof(..p, path = #Cons((a, b), p.path))
		@if(overlap || not(pair) || { a.binding == 0 && b.binding == 0 }, prove(a, b, next, overlap), {
			lists.find(p.answers.get(), (answer) { matches(answer.0, a, b) })
			|> (#Some((_, result))) { result }
			 & (#None()) {
				before = p.assumptions.get()
				result = prove(a, b, next, #False())
				@if(p.assumptions.get() == before, p.answers.put(#Cons(((a, b), result), p.answers.get())), ())
				result
			 }
		})
	 }
}

rows = (a : #Node, b : #Node, p : #Proof) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	arrays.all(a.parts, (item) {
		need = expand(item)
		arrays.exists(b.parts, (other) {
			have = expand(other)
			{ have.rest == "positions" && have.name == need.name }
				|| { have.binding != 0 && have.binding == need.binding && relation(have, need, p, #False()) }
		})
	})
}

products = (a : #Node, b : #Node, p : #Proof, overlap : Bool) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	left = (i : Int, pos : Int) -> Bool {
		arrays.get(a.parts, i)
		|> (#None()) { #True() }
		 & (#Some(arg) ? arg.rest != "single") {
			accepts = overlap || {
				rest = extra(b, arg.rest == "labels")
				rest
				|> (#None()) { #False() }
				 & (#Some(_) ? arg.rest == "others") { options.is_some(extra(b, #True())) }
				 & (#Some(t)) { relation(arg, t, p, #False()) }
			}
			accepts && left(i + 1, pos)
		 }
		 & (#Some(arg)) {
			target = key(b, pos, arg.label) |> (#None()) { extra(b, arg.label != "") } & (item) { item }
			ok = target
				|> (#None()) { overlap && options.is_some(arg.fallback) }
				 & (#Some(t)) { relation(arg, t, p, overlap) }
			ok && left(i + 1, @if(arg.label == "", pos + 1, pos))
		 }
	}
	right = (i : Int, pos : Int) -> Bool {
		arrays.get(b.parts, i)
		|> (#None()) { #True() }
		 & (#Some(item) ? item.rest != "single") { right(i + 1, pos) }
		 & (#Some(item)) {
			optional = options.is_some(item.fallback)
			ok = key(a, pos, item.label)
				|> (#Some(arg)) { overlap || options.is_none(arg.fallback) || optional }
				 & (#None()) {
					// A further label on the left can supply an optional key on the right.
					extra(a, item.label != "")
					|> (#None()) { optional }
					 & (#Some(rest) ? overlap) { optional || relation(rest, item, p, #True()) }
					 & (#Some(rest)) { optional && relation(rest, item, p, #False()) }
				 }
			ok && right(i + 1, @if(item.label == "", pos + 1, pos))
		 }
	}
	@if(a.row || b.row, overlap || rows(a, b, p), left(0, 0) && right(0, 0))
}

// Several branches may together cover a callback whose input has a union.
covers = (branches : #Node, wanted : #Node, p : #Proof) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	input = part(wanted, 0)
	split = arrays.find_index(input.parts, (item) { item.rest == "single" && expand(item).form == "choice" })
	split
	|> (#None()) { #False() }
	 & (#Some(i)) {
		item = part(input, i)
		arrays.all(expand(item).parts, (t) {
			piece = keys(arrays.set(input.parts, i, field(t, item.label)))
			relation(branches, arrow(piece, part(wanted, 1), wanted.needs), p, #False())
		})
	 }
}

impossible = (t : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	atom(t, "#Fail") && not(arrays.is_empty(t.arguments)) && empty(arrays.at(t.arguments, 0))
}

// The service offered by the caller must satisfy the one the function requires.
requirements = (needs : Array[#Node], offers : Array[#Node], p : #Proof) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	arrays.all(needs, (item) {
		required = expand(item)
		impossible(required) || arrays.exists(offers, (offer) {
			have = expand(offer)
			@if(required.rest == "positions" || have.rest == "positions", required.rest == have.rest && required.name == have.name, {
				required.binding != 0 && required.binding == have.binding && includes(structure(have), structure(required), p)
			})
		})
	})
}

functions = (a : #Node, b : #Node, p : #Proof) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	input = part(b, 0)
	actual = @if(arrays.is_empty(a.parameters), #Some(a), instantiate(a, input))
	actual
	|> (#None()) { #False() }
	 & (#Some(fn)) {
		params = part(fn, 0)
		names = arrays.all(arrays.indexed(input.parts), ((i, item)) {
			item.parameter == "" || {
				key(params, i) |> (#Some(given)) { given.parameter == item.parameter } & (#None()) { #False() }
			}
		})
		names && includes(input, params, p) && includes(part(fn, 1), part(b, 1), p) && requirements(fn.needs, b.needs, p)
	 }
}

data = (t : #Node, p : #Proof, overlap : Bool) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	t.form
	|> (_ ? t.form == "arrow" || atom(t, "Handle") || { not(overlap) && atom(t, "Any") }) { #False() }
	 & (_ ? atom(t, "Array")) { overlap || relation(arrays.at(t.arguments, 0), named("Data"), p, #False()) }
	 & (_) {
		set = @if(constructor(t), structure(t), t)
		set.form != "keys" || arrays.all(set.parts, (item) {
			{ overlap && { item.rest != "single" || options.is_some(item.fallback) } }
				|| { item.rest != "others" && relation(item, named("Data"), p, overlap) }
		})
	 }
}

primitive = (a : #Node, b : #Node, p : #Proof, overlap : Bool) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	a.form
	|> (_ ? a.binding != 0 && a.binding == b.binding && { a.form == "keys" || b.form == "keys" }) {
		products(structure(a), structure(b), p, overlap)
	}
	 & (_ ? a.form != b.form) { #False() }
	 & ("named") {
		// A handle can both produce and consume its argument.
		a.binding == b.binding && { a.binding != 0 || a.name == b.name } && {
			{ overlap && { atom(a, "Array") || atom(a, "Handle") } } || {
				arrays.length(a.arguments) == arrays.length(b.arguments)
					&& { not(atom(a, "Handle")) || relation(arrays.at(b.arguments, 0), arrays.at(a.arguments, 0), p, #False()) }
					&& arrays.all(arrays.zip(a.arguments, b.arguments), ((x, y)) { relation(x, y, p, overlap) })
			}
		}
	 }
	 & ("keys") { a.binding == b.binding && products(a, b, p, overlap) }
	 & ("arrow") { overlap || functions(a, b, p) }
	 & (_) { #True() }
}

boolean = (x : #Node) -> Bool { atom(x, "#True") || atom(x, "#False") }

prove = (left : #Node, right : #Node, p : #Proof, overlap : Bool) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	left.form
	|> (_ ? atom(left, "Bool") && boolean(right)) { overlap }
	 & (_ ? atom(right, "Bool") && { boolean(left) || atom(left, "Bool") }) { #True() }
	 & (_) {
		a = expand(left)
		b = expand(right)
		test = (x : #Node, y : #Node) { relation(x, y, p, overlap) }
		a.form
		|> (_ ? atom(a, "?") || atom(b, "?")) { #True() }
		 & (_ ? b.form == "except") { #False() }
		 & ("choice") {
			first = test(part(a, 0), b)
			@if(first == overlap, first, test(part(a, 1), b))
		 }
		 & (_ ? b.form == "choice") { test(a, part(b, 0)) || test(a, part(b, 1)) }
		 & (_ ? b.form == "both") { test(a, part(b, 0)) && test(a, part(b, 1)) }
		 & ("both") {
			first = test(part(a, 0), b)
			@if(overlap, first && test(part(a, 1), b), first || test(part(a, 1), b) || { b.form == "arrow" && covers(a, b, p) })
		 }
		 & ("except") { not(overlap) && test(part(a, 0), b) }
		 & (_ ? unknown(a) || unknown(b)) {
			overlap || atom(a, "Never") || atom(b, "Any") || { unknown(a) && unknown(b) && a.name == b.name }
		 }
		 & (_ ? atom(b, "Data") || { overlap && atom(a, "Data") }) { data(@if(atom(b, "Data"), a, b), p, overlap) }
		 & ("literal" ? b.form == "literal") { types.literal_equal(a, b) }
		 & (_ ? b.form == "literal" && not(overlap)) { #False() }
		 & (_) { primitive(base(a), base(b), p, overlap) }
	 }
}

simple = (a : #Node, b : #Node, overlap : Bool) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool { relation(a, b, proof(), overlap) }

// A reference without type arguments denotes the same set at every
// use of the definition, including a repeated request for a service.
plain_reference = (t : #Node) -> Bool { t.form == "named" && t.binding != 0 && arrays.is_empty(t.arguments) }

search_empty = (t : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	finite.decide(t, named("Never"), #False())
	|> (#Some(value)) { value }
	 & (#None()) { not(witnesses.witness(#Cons(t, #Nil()), #Nil(), simple)) }
}

// empty is true if the type has no finite value.
empty = (t : #Node) <- (defs : #Bindings, _ : #Fail[#Fault]) -> Bool {
	@if(not(plain_reference(t)), search_empty(t), {
		defs.empty_types.find(t.binding)
		|> (#Some(value)) { value }
		 & (#None()) {
			value = search_empty(t)
			defs.empty_types.put(t.binding, value)
			value
		 }
	})
}

// subset decides inclusion by searching for a counterexample.
subset = (a : #Node, b : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	finite.decide(a, b, #False())
	|> (#Some(value)) { value }
	 & (#None()) { not(witnesses.witness(#Cons(a, #Nil()), #Cons(b, #Nil()), simple)) }
}

operation = (t : #Node) -> Bool { t.form == "choice" || t.form == "both" || t.form == "except" }

includes = (a : #Node, b : #Node, p : #Proof) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	relation(a, b, p, #False()) || {
		x = expand(a)
		y = expand(b)
		not(x.row || y.row) && { atom(x, "Array") || x.form == "keys" || operation(x) || constructor(x) || operation(y) }
			&& subset(a, b)
	}
}

// fits tries the structural proof first. A product can fall into a union even when
// no one branch of the union covers all possible combinations of its fields.
fits = (a : #Node, b : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	finite.decide(a, b, #False())
	|> (#Some(value)) { value }
	 & (#None()) { includes(a, b, proof()) }
}

// overlaps asks for a value in both types.
overlaps = (a : #Node, b : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	a.form
	|> (_ ? a.form == "hole" || b.form == "hole" || atom(a, "?") || atom(b, "?")) { #True() }
	 & (_ ? atom(a, "Never") || atom(b, "Never")) { #False() }
	 & (_ ? a.binding == b.binding && plain_reference(a) && plain_reference(b)) { not(empty(a)) }
	 & (_ ? { atom(a, "Bool") && boolean(b) } || { atom(b, "Bool") && boolean(a) }) { #True() }
	 & (_) {
		finite.decide(a, b, #True())
		|> (#Some(value)) { value }
		 & (#None()) { witnesses.witness(#Cons(a, #Cons(b, #Nil())), #Nil(), simple) }
	 }
}

// unite combines information from different calls or branches [4.10].
unite = (a : #Node, b : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	a.form
	|> (_ ? a.form == "hole" || atom(a, "Never")) { b }
	 & (_ ? b.form == "hole" || atom(b, "Never")) { a }
	 & (_ ? atom(a, "?") || atom(b, "?")) { @if(atom(a, "?"), a, b) }
	 & (_ ? atom(a, "Any") || atom(b, "Any")) { @if(atom(a, "Any"), a, b) }
	 & ("except" ? fits(part(a, 1), b) && fits(b, part(a, 0))) { part(a, 0) }
	 & (_ ? b.form == "except" && fits(part(b, 1), a) && fits(a, part(b, 0))) { part(b, 0) }
	 & (_ ? unknown(a) || unknown(b)) { @if(a.form == b.form && a.name == b.name, a, combine("choice", a, b)) }
	 & (_ ? boolean(a) && boolean(b) && a.name != b.name) { types.beside(a, "Bool") }
	 & (_ ? { a.form == "except" && unknown(part(a, 0)) } || { b.form == "except" && unknown(part(b, 0)) }) { combine("choice", a, b) }
	 & (_ ? fits(a, b)) { b }
	 & (_ ? fits(b, a)) { a }
	 & (_) { combine("choice", a, b) }
}

// need inserts a service in definition-name order. A function can fail with the union
// of the failures of its callees. A repeated service must admit a common provider.
need = (before : Array[#Node], item : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Array[#Node] {
	@if(item.rest == "positions", {
		item.form
		|> ("keys") { arrays.fold(item.parts, before, need) }
		 & (_ ? atom(item, "Never") || arrays.exists(before, (t) { t.name == item.name })) { before }
		 & (_) { arrays.append(before, arrays.of(item)) }
	}, {
		service = expand(item)
		@if(service.binding == 0 || impossible(service), before, {
			arrays.find_index(before, (other) { other.binding == service.binding })
			|> (#Some(i)) {
				other = arrays.at(before, i)
				@if(atom(other, "#Fail") && not(arrays.is_empty(other.arguments)) && not(arrays.is_empty(service.arguments)), {
					t = reference(binding(other.binding).target)
					errors = unite(arrays.at(other.arguments, 0), arrays.at(service.arguments, 0))
					arrays.set(before, i, #Node(..t, arguments = arrays.of(errors)))
				}, {
					@if(overlaps(other, service), before, {
						fail("4.6", service.token.at, "The needs " <> describe(other) <> " and " <> describe(service) <> " contradict each other.")
					})
				})
			}
			 & (#None()) {
				name = binding(service.binding).target.name
				i = arrays.find_index(before, (other) { other.rest != "single" || compare(binding(other.binding).target.name, name) > 0 })
				n = options.default_value(i, arrays.length(before))
				arrays.concat(arrays.of(arrays.take(before, n), arrays.of(service), arrays.skip(before, n)))
			 }
		})
	})
}

// domain gives the union of the inputs accepted by all branches.
domain = (type : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	t = expand(type)
	t.form
	|> ("arrow") { part(t, 0) }
	 & ("both") { combine("choice", domain(part(t, 0)), domain(part(t, 1))) }
	 & (_) { named("Never") }
}

// place assigns argument types to the parameters of a function.
place = (input : #Node, args : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> (items = Array[#Node], ok = Bool) {
	placements.place(input, args, fits, unite)
}

// An #Arguments accumulates the type arguments of one application. A hole leaves
// a parameter free to receive more information.
#Arguments = (parameters = Array[String], actual = #State[Array[#Node]])

// arguments starts a fresh substitution.
arguments = (parameters : Array[String]) -> #Arguments {
	#Arguments(parameters = parameters, actual = cell(arrays.repeat(synthetic("hole", ""), arrays.length(parameters))))
}

// replace applies the substitution as it stands at this point in inference.
replace = (sub : #Arguments, t : #Node) -> #Node {
	@if(arrays.is_empty(sub.parameters), t, substitute(t, sub.parameters, sub.actual.get()))
}

parameter = (sub : #Arguments, name : String) -> Int {
	options.default_value(arrays.find_index(sub.parameters, (p) { p == name }), -1)
}

assign = (sub : #Arguments, i : Int, t : #Node) -> () { sub.actual.put(arrays.set(sub.actual.get(), i, t)) }

receive_needs = (sub : #Arguments, places : Array[#Node], given : Array[#Node]) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	arrays.each(places, (item) {
		i = parameter(sub, item.name)
		@if(item.rest == "positions" && item.binding == 0 && i >= 0, {
			before = arrays.at(sub.actual.get(), i)
			@if(before.form == "hole" || before.form == "keys", {
				known = arrays.fold(before.parts, arrays.of[#Node](), need)
				all = arrays.fold(given, known, (prior, x) {
					service = expand(x)
					supplied = arrays.exists(places, (p) {
						t = expand(p)
						t.binding != 0 && t.binding == service.binding
					})
					@if(supplied, prior, need(prior, service))
				})
				assign(sub, i, #Node(..keys(all), row = #True()))
			}, ())
		}, ())
	})
}

receive_arrow = (sub : #Arguments, param : #Node, arg : #Node, seen : List[Pair]) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	input = part(param, 0)
	fn = @if(arrays.is_empty(arg.parameters), arg, options.default_value(instantiate(arg, replace(sub, input)), arg))
	arrays.each_indexed(input.parts, (i, item) {
		n = parameter(sub, item.name)
		@if(item.form != "named" || n < 0 || arrays.at(sub.actual.get(), n).form == "hole", {
			options.each(key(part(fn, 0), i, item.label), (given) {
				@if(atom(given, "?"), (), collect(sub, item, given, seen))
			})
		}, ())
	})
	collect(sub, part(param, 1), part(fn, 1), seen)
	receive_needs(sub, param.needs, fn.needs)
	arrays.each(param.needs, (wanted) {
		@if(wanted.rest == "single", {
			actual = arrays.filter(fn.needs, (item) { item.binding == wanted.binding })
			arrays.each(actual, (t) { collect(sub, wanted, t, seen) })
			// A callback that never fails fixes its failure argument before a later
			// callback receives its input.
			@if(arrays.is_empty(actual) && atom(wanted, "#Fail") && not(arrays.is_empty(wanted.arguments)), {
				collect(sub, arrays.at(wanted.arguments, 0), named("Never"), seen)
			}, ())
		}, ())
	})
}

receive_choice = (sub : #Arguments, param : #Node, arg : #Node, seen : List[Pair]) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	arrays.find(param.parts, (t) { not(unknown(arg) || unknown(t)) && overlaps(arg, t) })
	|> (#Some(t)) { collect(sub, t, arg, seen) }
	 & (#None()) {
		free = arrays.filter(param.parts, (t) { unknown(t) && parameter(sub, t.name) >= 0 })
		@if(arrays.length(free) > 1, {
			names = "'" <> arrays.at(free, 0).name <> "' and '" <> arrays.at(free, 1).name <> "'"
			fail("4.10", param.token.at, "Both " <> names <> " can receive this argument.")
		}, options.each(arrays.first(free), (t) { collect(sub, t, arg, seen) }))
	 }
}

collect = (sub : #Arguments, param : #Node, arg : #Node, path : List[Pair]) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	recursive = { param.form == "named" && param.binding != 0 } || { arg.form == "named" && arg.binding != 0 }
	@if(param.form == "hole" || arg.form == "hole" || { recursive && lists.exists(path, (pair) { matches(pair, param, arg) }) }, (), {
		seen = @if(recursive, #Cons((param, arg), path), path)
		visit = (x : #Node, y : #Node) { collect(sub, x, y, seen) }
		i = @if(param.form == "named" && param.binding == 0, parameter(sub, param.name), -1)
		param.form
		|> (_ ? i >= 0) { assign(sub, i, unite(arrays.at(sub.actual.get(), i), arg)) }
		 & (_ ? alias(arg) && param.name != arg.name) { visit(param, expand(arg)) }
		 & (_ : "both" | "except") { visit(part(param, 0), arg) }
		 & ("arrow" ? arg.form == "both") {
			wanted = replace(sub, part(param, 0))
			left = overlaps(wanted, domain(part(arg, 0)))
			right = overlaps(wanted, domain(part(arg, 1)))
			@if(left || not(right), visit(param, part(arg, 0)), ())
			@if(right || not(left), visit(param, part(arg, 1)), ())
		 }
		 & (_ ? arg.form == "choice") { arrays.each(arg.parts, (t) { visit(param, t) }) }
		 & ("choice") { receive_choice(sub, param, arg, seen) }
		 & (
			"named" ? { arg.form == "named" || { arg.form == "keys" && arg.binding != 0 } }
				&& { param.name == arg.name || { param.binding != 0 && param.binding == arg.binding } }
				&& arrays.length(param.arguments) == arrays.length(arg.arguments)
		 ) {
			arrays.each(arrays.zip(param.arguments, arg.arguments), ((x, y)) { visit(x, y) })
		 }
		 & ("named" ? alias(param)) { visit(expand(param), arg) }
		 & ("keys" ? arg.form == "keys") {
			@if(param.row || arg.row, receive_needs(sub, param.parts, arg.parts), {
				_ = arrays.fold(param.parts, 0, (pos, item) {
					options.each(key(arg, pos, item.label), (t) { visit(item, t) })
					@if(item.label == "", pos + 1, pos)
				})
				()
			})
		 }
		 & ("arrow" ? arg.form == "arrow") { receive_arrow(sub, param, arg, seen) }
		 & (_) { () }
	})
}

// receive collects the constraints imposed by one argument. A second visit to a pair
// of recursive types would deliver exactly the same constraints.
receive = (sub : #Arguments, param : #Node, arg : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	@if(arrays.is_empty(sub.parameters), (), collect(sub, param, arg, #Nil()))
}

together = (a : Int, b : Int) -> Int { @if(a == b || b == 0, a, @if(a == 0, b, 3)) }

// variance returns 1 for a result, 2 for an input and 3 for a parameter used in both.
variance = (t : #Node, name : String, direction : Int = 1) -> Int {
	@if(atom(t, name) && t.binding == 0, direction, {
		mask = arrays.fold(arrays.indexed(t.parts), 0, (prior, (i, x)) {
			together(prior, variance(x, name, @if(t.form == "arrow" && i == 0, 3 - direction, direction)))
		})
		arrays.fold(t.arguments, mask, (prior, x) { together(prior, variance(x, name, direction)) })
	})
}

state = (params : Array[#Node], name : String) -> Bool {
	arrays.fold(params, 0, (mask, t) { @if(t.form == "arrow", together(mask, variance(t, name)), mask) }) == 3
}

widen = (calls : Array[Pair], name : String, t : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	arrays.exists(calls, ((p, a)) {
		p.form == "arrow" && a.form == "arrow" && arrays.exists(arrays.indexed(part(p, 0).parts), ((i, item)) {
			atom(item, name) && {
				key(part(a, 0), i, item.label)
				|> (#None()) { #False() }
				 & (#Some(bound)) { not(unknown(bound)) && fits(base(t), bound) }
			}
		})
	})
}

// solve specializes a call. The full output of one branch can make another branch
// applicable. Repeat until the input stops growing. An explicit argument takes precedence.
solve = (params : Array[String], explicit : Array[#Node], places : Array[#Node], given : Array[#Node]) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Arguments {
	sub = arguments(params)
	@if(arrays.is_empty(params), (), {
		calls = arrays.zip(places, given)
		arrays.each(calls, ((p, a)) { receive(sub, p, a) })
		arrays.each(calls, ((p, a)) {
			@if(p.form == "arrow" && a.form == "both", {
				input = part(p, 0)
				step = (n : Int) -> () {
					@if(n > 0, {
						before = replace(sub, input)
						receive(sub, p, a)
						@if(fits(replace(sub, input), before), (), step(n - 1))
					}, ())
				}
				step(2 * arrays.length(params) + 2)
			}, ())
		})
		arrays.each_indexed(params, (i, name) {
			t = arrays.at(sub.actual.get(), i)
			value = arrays.get(explicit, i)
				|> (#Some(x) ? x.form != "hole") { x }
				 & (_ ? t.form == "hole") { named("Never") }
				 & (_ ? t.form == "literal" && state(places, name) && widen(calls, name, t)) { base(t) }
				 & (_) { t }
			assign(sub, i, value)
		})
	})
	sub
}

// instantiate uses the requested input to determine the type arguments of a generic function.
instantiate = (fn : #Node, input : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Option[#Node] {
	params = part(fn, 0)
	placed = place(params, input)
	@if(not(placed.ok), #None(), {
		sub = solve(fn.parameters, arrays.of(), params.parts, placed.items)
		#Some(#Node(..replace(sub, fn), parameters = arrays.of()))
	})
}
