// SPDX-License-Identifier: GPL-3.0-or-later

// A parameter can stand for one type or for a sequence of services [4.6]. A spread in
// a list of needs distinguishes a service parameter from the rest of a set type.

(
	(#Place) = compiler/core,
	(#Fault, fail) = compiler/faults,
	(#Node) = compiler/syntax,
)

(
	mentions,
	need,
	kinds,
)

// mentions reports whether a type contains any of the given free parameters.
mentions = (t : #Node, names : Array[String]) -> Bool {
	found = (item : #Node) { mentions(item, names) }
	{ t.form == "named" && t.binding == 0 && arrays.contains(names, t.name) }
		|| arrays.exists(t.needs, found) || arrays.exists(t.parts, found) || arrays.exists(t.arguments, found)
}

// need finds a use of 'name' in a row of services, including a row supplied as an argument.
need = (t : #Node, name : String) -> Bool {
	spread = (item : #Node) { item.rest == "positions" && item.form == "named" && item.name == name }
	arrays.exists(t.needs, spread) || arrays.exists(t.parts, (part) { need(part, name) })
		|| arrays.exists(t.arguments, (arg) { { arg.form == "keys" && arrays.exists(arg.parts, spread) } || need(arg, name) })
}

data = (t : #Node, name : String) -> Bool {
	{ t.form == "named" && t.binding == 0 && t.name == name }
		|| arrays.exists(t.needs, (item) { item.rest == "single" && data(item, name) })
		|| arrays.exists(t.arguments, (arg) { data(arg, name) })
		|| arrays.exists(t.parts, (part) { { not(t.row) || part.rest != "positions" } && data(part, name) })
}

// kinds checks that each parameter stands for just one kind of argument.
kinds = (t : #Node, parameters : Array[String], at : #Place) <- (_ : #Fail[#Fault]) -> () {
	arrays.each(parameters, (name) {
		@if(need(t, name) && data(t, name), fail("4.6", at, "'" <> name <> "' cannot stand for both a type and a list of services."), ())
	})
}
