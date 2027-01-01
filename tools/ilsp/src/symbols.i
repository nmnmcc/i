// SPDX-License-Identifier: GPL-3.0-or-later

// Look up a symbol in a checked module. A file being edited may have
// a syntax tree but no type yet. Keep the declaration in either case.

(
	(#Bindings, binding) = compiler/bindings,
	(#Fault) = compiler/faults,
	(#Module) = compiler/modules,
	(#Node, part) = compiler/syntax,
	compiler/types,
	(#Typing, inferred, known, none) = compiler/typing,
	(Kind) = ilsp/sources,
)

(
	local,
	type_of,
	describe,
	detail,
	kind,
	expand,
	member,
)

// local finds a definition or a name imported unqualified.
local = (m : #Module, name : String) <- (defs : #Bindings) -> #Node {
	defs.units.find(m.id)
	|> (#None()) { none }
	 & (#Some(unit)) {
		id = bindings.lookup(unit.scope, name)
		defs.definitions.find(id) |> (#Some(b)) { b.target } & (#None()) { none }
	 }
}

// type_of prefers a checked type to a written annotation.
type_of = (target : #Node) <- (_ : #Typing) -> #Node {
	t = inferred(target)
	target.form
	|> ("define") { part(target, 0) }
	 & (_ ? target.form != "var" && options.is_some(target.spelling.key)) { target }
	 & (_ ? known(t)) { t }
	 & (_) { options.default_value(target.annotation, none) }
}

// describe leaves a missing or invalid type out of the result.
describe = (t : #Node) <- (_ : #Bindings) -> String {
	@if(known(t), catch(() { types.describe(t) }) |> (#Ok(value)) { value } & (#Error(_)) { "" }, "")
}

// detail is the path of a module or the type of a name.
detail = (target : #Node) <- (_ : #Bindings, _ : #Typing) -> String {
	@if(target.form == "input", target.token.text, describe(type_of(target)))
}

// kind selects a category using both the declaration and its inferred type.
kind = (target : #Node) <- (defs : #Bindings, _ : #Typing) -> Kind {
	target.form
	|> ("input") { "namespace" }
	 & (_ : "define" | "named") { "type" }
	 & (_) {
		b = defs.definitions.find(target.id)
		b
		|> (#Some(item) ? item.owner != 0 && options.is_none(item.value)) { "parameter" }
		 & (#Some(item) ? {
			v = options.default_value(item.value, none)
			v.form == "function" || v.form == "foreign"
		 }) { "function" }
		 & (_) {
			t = type_of(target)
			@if(t.form == "arrow" || t.form == "both", "function", "variable")
		 }
	 }
}

// expand follows type aliases when their declarations are valid.
expand = (t : #Node) <- (_ : #Bindings) -> #Node {
	catch(() { types.expand(t) }) |> (#Ok(outer)) { outer } & (#Error(_)) { none }
}

field = (type : #Node, name : String) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	t = types.expand(type)
	t.form
	|> ("except") { field(part(t, 0), name) }
	 & (_ : "both" | "choice") {
		a = field(part(t, 0), name)
		b = field(part(t, 1), name)
		@if(known(a) && known(b) && a.spelling.key != b.spelling.key, none, @if(known(a), a, b))
	 }
	 & (_) {
		body = @if(t.binding != 0 && binding(t.binding).constructor != 0, part(binding(t.binding).target, 0), t)
		options.default_value(types.key(body, -1, name), none)
	 }
}

// member returns a field only when its declaration is unambiguous.
member = (type : #Node, name : String) <- (_ : #Bindings) -> #Node {
	catch(() { field(type, name) }) |> (#Ok(target)) { target } & (#Error(_)) { none }
}
