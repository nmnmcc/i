// SPDX-License-Identifier: GPL-3.0-or-later

// Which types have values that a function can take and return as a number or a Boolean itself. This is the case if all
// values of the type are integers, all are floating-point numbers, or all are Booleans.

(
	(#Bindings, binding) = compiler/bindings,
	(Kind) = compiler/emit/code,
	(#Fault) = compiler/faults,
	(#Node, part) = compiler/syntax,
	(expand, key) = compiler/types,
)

(
	kind,
	covers,
	never,
	argument,
)

// The constructors #True and #False are the first two of the foundation.
truth = (t : #Node) <- (_ : #Bindings) -> Bool { t.binding != 0 && binding(t.binding).constructor >= 1 && binding(t.binding).constructor <= 2 }

// kind says how a value of a type can be passed on.
kind = (type : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Kind {
	t = expand(type)
	t.form
	|> ("literal") { t.token.kind |> ("int") { "int" } & ("float") { "float" } & (_) { "value" } }
	 & ("named" ? truth(t)) { "bool" }
	 & ("named" ? t.binding == 0) { t.name |> ("Int") { "int" } & ("Float") { "float" } & (_) { "value" } }
	 & ("choice") {
		first = kind(part(t, 0))
		@if(first == kind(part(t, 1)), first, "value")
	 }
	 & ("both") {
		first = kind(part(t, 0))
		@if(first == "value", kind(part(t, 1)), first)
	 }
	 & ("except") { kind(part(t, 0)) }
	 & (_) { "value" }
}

// covers means that a type has all values of a kind, so that there is nothing to test.
covers = (type : #Node, of : Kind) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	t = expand(type)
	kind(t) == of && {
		t.form
		|> ("named") { t.binding == 0 }
		 & ("choice") {
			a = expand(part(t, 0))
			b = expand(part(t, 1))
			truth(a) && truth(b) && a.binding != b.binding
		 }
		 & (_) { #False() }
	}
}

// never means that an expression of this type has no value: what it calls fails, or does not end.
never = (type : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	t = expand(type)
	t.form == "named" && t.binding == 0 && t.name == "Never"
}

// argument is the kind of a parameter, if all signatures agree on it. An optional one needs a word for its absence.
argument = (types : Array[#Node], position : Int, item : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Kind {
	kinds = arrays.map(types, (t) -> Kind {
		key(part(t, 0), position, item.label)
		|> (#Some(given) ? options.is_none(given.fallback)) { kind(given) }
		 & (_) { "value" }
	})
	@if(item.rest != "single" || options.is_some(item.fallback) || arrays.length(arrays.distinct(kinds)) != 1, "value", arrays.at(kinds, 0))
}
