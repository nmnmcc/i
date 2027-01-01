// SPDX-License-Identifier: GPL-3.0-or-later

// Narrow correlated fields together [4.3, 4.7]. When the first key of (0, Bool)
// remains 0 after subtracting (0, #True), its second key must be #False.

(
	(fits, overlaps, subset, unite) = compiler/algebra,
	(#Bindings, binding) = compiler/bindings,
	(#Fault) = compiler/faults,
	(#Node, part) = compiler/syntax,
	(atom, combine, equal, expand, extra, field, key, keys, named, structure, unknown) = compiler/types,
)

(
	intersect,
	without,
)

optional = (set : #Node) -> Bool { arrays.exists(set.parts, (x) { options.is_some(x.fallback) }) }

other = (set : #Node, item : #Node, position : Int) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	key(set, position, item.label)
	|> (#Some(t)) { t }
	 & (#None()) { extra(set, item.label != "") |> (#Some(t)) { t } & (#None()) { named("Never") } }
}

row = (t : #Node, items : Array[#Node]) -> #Node { #Node(..keys(items), binding = t.binding, arguments = t.arguments) }

common = (a : #Node, b : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	// The absence of an optional label can itself witness an intersection.
	@if(optional(a) || optional(b), combine("both", a, b), {
		shared = (x : #Node, y : #Node, label : Bool, omit : Bool) -> Array[#Node] {
			items = arrays.filter(x.parts, (item) { item.rest == "single" && { item.label != "" } == label })
			arrays.choose(arrays.indexed(items), ((i, item)) {
				@if(omit && options.is_some(key(y, i, item.label)), #None(), {
					#Some(field(intersect(item, other(y, item, i)), item.label))
				})
			})
		}
		before = arrays.flat_map(arrays.of(#False(), #True()), (label) {
			arrays.append(shared(a, b, label, #False()), shared(b, a, label, #True()))
		})
		@if(arrays.exists(before, (x) { atom(x, "Never") }), named("Never"), {
			rest = (label : Bool) -> Option[#Node] {
				(extra(a, label), extra(b, label))
				|> ((#Some(x), #Some(y))) {
					t = intersect(x, y)
					@if(atom(t, "Never"), #None(), #Some(field(t, rest = @if(label, "labels", "positions"))))
				}
				 & (_) { #None() }
			}
			x = rest(#False())
			y = rest(#True())
			after = (x, y)
				|> ((#Some(p), #Some(q)) ? atom(p, "Any") && atom(q, "Any")) { arrays.of(field(p, rest = "others")) }
				 & (_) { arrays.choose(arrays.of(x, y), (item) { item }) }
			row(a, arrays.append(before, after))
		})
	})
}

// intersect keeps the values that belong to both operands.
intersect = (a : #Node, b : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	a.form
	|> (_ ? atom(b, "Any") || atom(a, "Never")) { a }
	 & (_ ? atom(a, "Any") || atom(b, "Never")) { b }
	 & (_ ? unknown(a) || unknown(b)) { combine("both", a, b) }
	 & (_ ? not(overlaps(a, b))) { named("Never") }
	 & (_ ? fits(a, b)) { a }
	 & (_ ? fits(b, a)) { b }
	 & (_) {
		x = expand(a)
		y = expand(b)
		x.form
		|> ("except") { without(intersect(part(x, 0), b), part(x, 1)) }
		 & (_ ? y.form == "except") { without(intersect(part(y, 0), a), part(y, 1)) }
		 & ("choice") { unite(intersect(part(x, 0), b), intersect(part(x, 1), b)) }
		 & (_ ? y.form == "choice") { unite(intersect(part(y, 0), a), intersect(part(y, 1), a)) }
		 & ("keys" ? y.form == "keys") { common(x, y) }
		 & (_) { combine("both", a, b) }
	 }
}

// Subtract a row by the first field at which a fixed product differs.
// Leave the difference on an open part of the set for the witness search.
without_keys = (a : #Node, b : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Option[#Node] {
	open = arrays.exists(a.parts, (item) { item.rest != "single" })
	@if(open || optional(a) || optional(b), #None(), {
		next = (i : Int, n : Int, items : Array[#Node], before : #Node) -> #Node {
			arrays.get(a.parts, i)
			|> (#None()) { before }
			 & (#Some(one)) {
				test = other(b, one, n)
				rest = without(one, test)
				result = @if(atom(rest, "Never"), before, {
					piece = row(a, arrays.set(items, i, field(rest, one.label)))
					unite(before, piece)
				})
				same = intersect(one, test)
				@if(atom(same, "Never"), result, {
					next(i + 1, @if(one.label == "", n + 1, n), arrays.set(items, i, field(same, one.label)), result)
				})
			 }
		}
		#Some(next(0, 0, a.parts, named("Never")))
	})
}

single_field = (t : #Node, pattern : #Node) <- (_ : #Bindings) -> Bool {
	t.binding != 0 && t.binding == pattern.binding && arrays.length(t.arguments) == 1 && arrays.length(pattern.arguments) == 1 && {
		def = part(binding(t.binding).target, 0)
		arrays.length(def.parts) == 1 && not(arrays.is_empty(def.parameters)) && atom(part(def, 0), arrays.at(def.parameters, 0))
	}
}

difference = (type : #Node, t : #Node, pattern : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	covered = @if(pattern.form == "keys", subset(type, pattern), fits(type, pattern))
	t.form
	|> (_ ? covered) { named("Never") }
	 & (_ ? not(overlaps(type, pattern))) { type }
	 & (_ ? single_field(t, pattern)) {
		arg = without(arrays.at(t.arguments, 0), arrays.at(pattern.arguments, 0))
		@if(atom(arg, "Never"), arg, #Node(..t, arguments = arrays.of(arg)))
	 }
	 & ("except" ? pattern.form == "keys" && expand(part(t, 0)).form == "keys") {
		without_keys(expand(part(t, 0)), pattern)
		|> (#Some(basic)) { without(basic, part(t, 1)) }
		 & (#None()) { combine("except", type, pattern) }
	 }
	 & (_ ? pattern.form == "keys") {
		shape = @if(t.form == "named" && t.binding != 0 && pattern.binding == t.binding, {
			#Node(..structure(t), binding = t.binding, arguments = t.arguments)
		}, t)
		rest = @if(shape.form == "keys", without_keys(shape, pattern), #None())
		rest |> (#Some(result)) { result } & (#None()) { combine("except", type, pattern) }
	 }
	 & (_) { combine("except", type, pattern) }
}

// without removes every value matched by 'pattern'. Retain the original alias
// if subtracting from each of its alternatives made no change.
without = (type : #Node, pattern : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	type.form
	|> (_ ? type.form == "hole" || atom(type, "?") || atom(type, "Never") || atom(pattern, "Never")) { type }
	 & (_ ? atom(pattern, "Any") || { unknown(type) && type.name == pattern.name }) { named("Never") }
	 & (_ ? unknown(type) || unknown(pattern)) { combine("except", type, pattern) }
	 & (_ ? atom(type, "Bool") && pattern.binding != 0 && { atom(pattern, "#True") || atom(pattern, "#False") }) {
		types.beside(pattern, @if(atom(pattern, "#True"), "#False", "#True"))
	 }
	 & (_) {
		t = expand(type)
		@if(t.form == "choice", {
			a = without(part(t, 0), pattern)
			b = without(part(t, 1), pattern)
			@if(equal(a, part(t, 0)) && equal(b, part(t, 1)), type, unite(a, b))
		}, difference(type, t, pattern))
	 }
}
