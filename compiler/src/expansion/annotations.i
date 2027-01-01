// SPDX-License-Identifier: GPL-3.0-or-later

// Translate the type forms in a syntax value [7.1]. Set types and set
// patterns share the same representation of keys and rest arguments.

(
	(child, expect, invalid, label, list, literal, mark, name, names, optional, token) = compiler/expansion/parts,
	(#Fault) = compiler/faults,
	(#Tree) = compiler/quotation,
	(#Node, binary, node) = compiler/syntax,
	compiler/tables,
)

(
	members,
	arguments,
	type,
)

// members reads a set. Named fields do not advance the positional index.
members = (s : #Tree, serial : Int, read : (#Tree, Int) <- (#Fail[#Fault]) -> #Node) <- (_ : #Fail[#Fault]) -> #Node {
	parameters = s.kind == "TParameters"
	items = list(s, 0)
	rest = child(s, 1)
	position = tables.counter()
	fields = coroutines.collect((emit : (#Node) -> ()) {
		arrays.each(items, (pair) {
			expect(pair, "Tuple", @if(parameters, 4, 2))
			key = child(pair, 0)
			item = read(child(pair, @if(parameters, 3, 1)), serial)
			field = @if(key.kind == "KLab", #Node(..item, label = label(key, serial)), {
				expect(key, "KPos", 1)
				@if(child(key, 0).text == show(position() - 1), item, invalid(key, "Nonconsecutive positions."))
			})
			@if(parameters, {
				n = optional(pair, 1) |> (#Some(v)) { name(v, serial) } & (#None()) { "" }
				fallback = @if(child(pair, 2).text == "True", #Some(node("var", mark(pair), "_")), #None())
				emit(#Node(..field, parameter = n, fallback = fallback))
			}, emit(field))
		})
		expect(rest, "Others", 3)
		@if(child(rest, 0).text == "True", emit(#Node(..node("var", mark(rest), "_"), rest = "others")), ())
		options.each(optional(rest, 1), (v) { emit(#Node(..read(v, serial), rest = "positions")) })
		options.each(optional(rest, 2), (v) { emit(#Node(..read(v, serial), rest = "labels")) })
	})
	node("keys", mark(s), parts = fields)
}

// arguments preserves a hole for an inferred argument.
arguments = (items : Array[#Tree], serial : Int) <- (_ : #Fail[#Fault]) -> Array[#Node] {
	arrays.map(items, (s) { @if(s.kind == "THole", node("hole", mark(s)), type(s, serial)) })
}

arrow = (s : #Tree, item : #Tree, serial : Int) <- (_ : #Fail[#Fault]) -> #Node {
	expect(item, "Arrow", 4)
	params = type(child(item, 0), serial)
	result = type(child(item, 3), serial)
	@if(params.form == "keys", (), invalid(s, "Expected a set of parameters."))
	needs = arrays.map(list(item, 1), (v) { type(v, serial) })
	vars = arrays.map(list(item, 2), (v) { #Node(..node("named", mark(s), name(v, serial)), rest = "positions") })
	#Node(..binary("arrow", mark(s), params, result), needs = arrays.append(needs, vars))
}

// type reconstructs a type, leaving name resolution to the caller.
type = (s : #Tree, serial : Int) <- (_ : #Fail[#Fault]) -> #Node {
	bad = () { invalid(s, "'" <> s.kind <> "' is not the syntax of a type.") }
	s.kind
	|> (_ : "Type" | "TGroup") { type(child(s, 0), serial) }
	 & ("TLiteral") { literal(child(s, 0)) }
	 & ("TName") {
		n = name(child(s, 0), serial)
		#Node(..node("named", token(s, n, "type"), n), arguments = arguments(list(s, 1), serial))
	 }
	 & (_ : "TSet" | "TParameters") { members(s, serial, type) }
	 & ("TGeneric") { #Node(..type(child(s, 1), serial), parameters = names(list(s, 0), serial)) }
	 & (_ : "TBoth" | "TWithout") {
		form = @if(s.kind == "TBoth", "both", "except")
		binary(form, mark(s), type(child(s, 0), serial), type(child(s, 1), serial))
	 }
	 & (_ : "TOr" | "TFn") {
		choice = s.kind == "TOr"
		items = arrays.map(list(s, 0), (t) { @if(choice, type(t, serial), arrow(s, t, serial)) })
		arrays.reduce(items, (a, b) { binary(@if(choice, "choice", "both"), mark(s), a, b) })
		|> (#Some(result)) { result }
		 & (#None()) { bad() }
	 }
	 & (_) { bad() }
}
