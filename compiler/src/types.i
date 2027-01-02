// SPDX-License-Identifier: GPL-3.0-or-later

// A written type and an inferred type use the same tree [4]. A name points to its
// declaration. Opening an alias substitutes its arguments without unfolding the fields
// of a recursive set. Key information belongs to an occurrence of a type.

(
	(#Bindings, binding, lookup) = compiler/bindings,
	(#Fault, fail) = compiler/faults,
	compiler/literals,
	(#Node, Rest, binary, node, part, synthetic) = compiler/syntax,
	(substitute) = compiler/syntax/changes,
)

(
	named,
	reference,
	beside,
	keys,
	arrow,
	combine,
	field,
	atom,
	unknown,
	alias,
	constructor,
	check_alias,
	expand,
	structure,
	signatures,
	key,
	extra,
	base,
	literal_equal,
	equal,
	describe,
)

// named makes a built-in type or a type parameter.
named = (name : String) -> #Node { synthetic("named", name) }

// reference names a declaration.
reference = (target : #Node) -> #Node { #Node(..node("named", target.token, target.name), binding = target.id) }

// beside names a type from the module that defined 't'.
beside = (t : #Node, name : String) <- (defs : #Bindings) -> #Node {
	id = @if(t.binding == 0, 0, {
		file = binding(t.binding).target.token.at.file
		lookup(defs.units.get(file).scope, name)
	})
	#Node(..named(name), binding = id)
}

// keys makes a product type in source order.
keys = (items : Array[#Node] = arrays.of()) -> #Node {
	#Node(..synthetic("keys", ""), parts = items)
}

// arrow makes a function type.
arrow = (input : #Node, result : #Node, needs : Array[#Node] = arrays.of()) -> #Node {
	#Node(..synthetic("arrow", "->"), parts = arrays.of(input, result), needs = needs)
}

// combine keeps the two operands of a type operation, without simplifying them.
combine = (form : "choice" | "both" | "except", a : #Node, b : #Node) -> #Node {
	name = form |> ("choice") { "|" } & ("both") { "&" } & ("except") { "-" }
	binary(form, synthetic(form, name).token, a, b)
}

// field places a type at a key, dropping the name and default of its former use.
field = (t : #Node, label : String = "", rest : Rest = "single") -> #Node {
	#Node(..t, label = label, rest = rest, parameter = "", fallback = #None())
}

// atom tests a type name without expanding it.
atom = (t : #Node, name : String) -> Bool { t.form == "named" && t.name == name }

// unknown distinguishes free type parameters and incomplete information from known types.
unknown = (t : #Node) -> Bool {
	t.form == "hole" || {
		t.form == "named" && t.binding == 0 && {
			t.name
			|> (_ : "Int" | "String" | "Float" | "Bool" | "Array" | "Bytes" | "Handle" | "Data" | "Any" | "Never") { #False() }
			 & (_) { #True() }
		}
	}
}

// constructor tests for a nominal definition.
constructor = (t : #Node) <- (_ : #Bindings) -> Bool {
	t.binding != 0 && binding(t.binding).constructor != 0
}

// alias tests for an expandable name.
alias = (t : #Node) <- (_ : #Bindings) -> Bool {
	t.form == "named" && t.binding != 0 && not(constructor(t))
}

// Only parameters outside a set, array or function can carry an unguarded cycle.
// A pending entry marks a definition on the current path. A completed entry records
// which of its parameters can expose a reference to an enclosing definition.
exposed = (t : #Node, names : Array[String]) <- (defs : #Bindings, _ : #Fail[#Fault]) -> Array[String] {
	visit = (item : #Node) { exposed(item, names) }
	t.form
	|> (_ ? t.form == "keys" || t.form == "arrow" || atom(t, "Array")) { arrays.of() }
	 & ("named" ? t.binding != 0) {
		other = binding(t.binding)
		@if(other.constructor != 0 || defs.invalid.has(t.binding) || other.target.form != "define", arrays.of(), {
			through = exposure(other.target, t)
			arguments = arrays.zip(part(other.target, 0).parameters, t.arguments)
			arrays.flat_map(arguments, ((name, arg)) { @if(arrays.contains(through, name), visit(arg), arrays.of()) })
		})
	 }
	 & (_) {
		own = @if(t.form == "named" && arrays.contains(names, t.name), arrays.of(t.name), arrays.of())
		arrays.append(own, arrays.append(arrays.flat_map(t.parts, visit), arrays.flat_map(t.arguments, visit)))
	 }
}

exposure = (target : #Node, site : #Node) <- (defs : #Bindings, _ : #Fail[#Fault]) -> Array[String] {
	defs.exposed.find(target.id)
	|> (#Some(#Some(names))) { names }
	 & (#Some(#None())) { fail("4.2", site.token.at, "Unguarded cycle through '" <> target.name <> "'.") }
	 & (#None()) {
		defs.exposed.put(target.id, #None())
		body = part(target, 0)
		catch(() { arrays.distinct(exposed(body, body.parameters)) })
		|> (#Ok(names)) {
			defs.exposed.put(target.id, #Some(names))
			names
		}
		 & (#Error(error)) {
			defs.exposed.remove(target.id)
			raise(error)
		 }
	 }
}

// check_alias checks a definition even if no expression in the program uses it.
check_alias = (target : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	_ = exposure(target, target)
	()
}

definition = (t : #Node) <- (_ : #Bindings) -> #Node {
	target = binding(t.binding).target
	body = part(target, 0)
	parameters = arrays.append(body.parameters, target.parameters)
	@if(arrays.is_empty(parameters) || arrays.is_empty(t.arguments), body, {
		#Node(..substitute(body, parameters, t.arguments), parameters = arrays.of())
	})
}

// expand follows aliases to a type with a known outer form.
expand = (t : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	@if(alias(t), {
		check_alias(binding(t.binding).target)
		expand(definition(t))
	}, t)
}

// structure opens a nominal type by one level to inspect its keys.
structure = (type : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	t = expand(type)
	@if(t.form == "named" && constructor(t), definition(t), t)
}

// signatures lists the function types that the type of a function consists of, or nothing if one part is no function.
signatures = (type : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Array[#Node] {
	t = expand(type)
	t.form
	|> ("both") {
		a = signatures(part(t, 0))
		b = signatures(part(t, 1))
		@if(arrays.is_empty(a) || arrays.is_empty(b), arrays.of(), arrays.append(a, b))
	}
	 & ("arrow") { arrays.of(t) }
	 & (_) { arrays.of() }
}

// key finds a required or optional key. A label takes precedence over the position.
key = (type : #Node, position : Int, label : String = "") <- (_ : #Bindings, _ : #Fail[#Fault]) -> Option[#Node] {
	t = structure(type)
	find = (i : Int, n : Int) -> Option[#Node] {
		arrays.get(t.parts, i)
		|> (#None()) { #None() }
		 & (#Some(x) ? x.rest != "single") { find(i + 1, n) }
		 & (#Some(x) ? label != "") { @if(x.label == label, #Some(x), find(i + 1, n)) }
		 & (#Some(x) ? x.label != "") { find(i + 1, n) }
		 & (#Some(x)) { @if(n == 0, #Some(x), find(i + 1, n - 1)) }
	}
	@if(t.form == "keys", find(0, position), #None())
}

// extra is the type of a further position or label, if the set accepts one.
extra = (t : #Node, label : Bool) -> Option[#Node] {
	kind = @if(label, "labels", "positions")
	arrays.find(t.parts, (item) { item.rest == "others" || item.rest == kind })
	|> options.map((item) { @if(item.rest == "others", named("Any"), item) })
}

// base widens a literal to its primitive type.
base = (t : #Node) -> #Node {
	@if(t.form == "literal", named(t.token.kind |> ("int") { "Int" } & ("float") { "Float" } & (_) { "String" }), t)
}

// literal_equal compares literal values, including alternative spellings of the same string.
literal_equal = (a : #Node, b : #Node) <- (_ : #Fail[#Fault]) -> Bool {
	a.token.kind == b.token.kind && {
		a.name == b.name || {
			a.token.kind
			|> ("float") { strings.parse_float(a.name) == strings.parse_float(b.name) }
			 & ("string") { literals.unescape(a.token.text, a.token.at) == literals.unescape(b.token.text, b.token.at) }
			 & (_) { #False() }
		}
	}
}

// Stop at the first difference. Empty arguments and needs are common,
// and an answer never requires a temporary array of pairs.
same = (left : Array[#Node], right : Array[#Node], fields : Bool, i : Int) -> Bool {
	i == arrays.length(left) || {
		a = arrays.at(left, i)
		b = arrays.at(right, i)
		keys = not(fields) || {
			a.rest == b.rest && a.label == b.label && a.parameter == b.parameter && options.is_some(a.fallback) == options.is_some(b.fallback)
		}
		keys && equal(a, b) && same(left, right, fields, i + 1)
	}
}

// equal compares the structure of two types without looking through names or comparing
// positions in source files. A key matters only as a part of its enclosing type.
equal = (a : #Node, b : #Node) -> Bool {
	a.form == b.form && a.binding == b.binding && a.name == b.name &&
		arrays.length(a.arguments) == arrays.length(b.arguments) && arrays.length(a.parts) == arrays.length(b.parts) &&
		arrays.length(a.needs) == arrays.length(b.needs) && same(a.arguments, b.arguments, #False(), 0) &&
		same(a.parts, b.parts, #True(), 0) && same(a.needs, b.needs, #False(), 0)
}

items = (values : Array[#Node], open : String, close : String) <- (_ : #Bindings, _ : #Fail[#Fault]) -> String {
	fields = arrays.map(values, (item) {
		item.rest
		|> (_ ? item.form == "hole") { "_" }
		 & ("others") { ".." }
		 & (_) {
			start = item.rest
				|> ("labels") { ".. = " }
				 & ("positions") { ".." }
				 & (_ ? item.label != "") { item.label <> " = " }
				 & (_ ? item.parameter != "") { item.parameter <> " : " }
				 & (_) { "" }
			start <> display(item, 0) <> @if(options.is_some(item.fallback), " = _", "")
		 }
	})
	open <> strings.join(fields, ", ") <> close
}

display = (type : #Node, precedence : Int) <- (_ : #Bindings, _ : #Fail[#Fault]) -> String {
	t = @if(alias(type) && strings.contains(type.token.text, "~"), expand(type), type)
	parameters = @if(arrays.is_empty(t.parameters), "", "[" <> strings.join(t.parameters, ", ") <> "]")
	body = t.form
		|> ("keys") { items(t.parts, "(", ")") }
		 & ("arrow") {
			needs = @if(arrays.is_empty(t.needs), "", items(t.needs, " <- (", ")"))
			display(part(t, 0), 0) <> needs <> " -> " <> display(part(t, 1), 0)
		 }
		 & (form : "choice" | "both" | "except") {
			p = @if(form == "choice", 1, 2)
			op = form |> ("choice") { " | " } & ("both") { " & " } & ("except") { " - " }
			text = display(part(t, 0), p) <> op <> display(part(t, 1), @if(form == "except", p + 1, p))
			@if(precedence > p, "{ " <> text <> " }", text)
		 }
		 & (_) { @if(t.name == "", "?", t.name) <> @if(arrays.is_empty(t.arguments), "", items(t.arguments, "[", "]")) }
	parameters <> body
}

// describe writes a type in the notation of 'i types'.
describe = (t : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> String { display(t, 0) }
