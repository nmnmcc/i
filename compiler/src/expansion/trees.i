// SPDX-License-Identifier: GPL-3.0-or-later

// Reconstruct a syntactic expression or a list of definitions from a
// macro result [7.1]. A fresh serial identifies a template's binders [7.2].

(
	(arguments, members, type) = compiler/expansion/annotations,
	(child, expect, invalid, label, list, literal, mark, name, names, optional, token, variable) = compiler/expansion/parts,
	(#Fault, fail) = compiler/faults,
	(#Tree) = compiler/quotation,
	(#Node, binary, node, unary) = compiler/syntax,
	(#Token) = compiler/tokens,
)

(
	result,
)

pattern = (s : #Tree, serial : Int) <- (_ : #Fail[#Fault]) -> #Node {
	wild = () { node("var", token(s, "_", "ignored"), "_") }
	s.kind
	|> (_ : "Var" | "PName") { variable(s, serial) }
	 & ("PWild") { wild() }
	 & ("PLit") { literal(child(s, 0)) }
	 & ("PAnn") {
		x = optional(s, 0) |> (#Some(v)) { variable(v, serial) } & (#None()) { wild() }
		#Node(..x, annotation = #Some(type(child(s, 1), serial)))
	 }
	 & ("PSet") { members(s, serial, pattern) }
	 & ("PCon") {
		x = members(child(s, 1), serial, pattern)
		n = name(child(s, 0), serial)
		#Node(..x, name = n, token = token(s, n, "type"))
	 }
	 & ("PDefault") { #Node(..pattern(child(s, 0), serial), fallback = #Some(expression(child(s, 1), serial))) }
	 & (_) { invalid(s, "'" <> s.kind <> "' is not the syntax of a pattern.") }
}

set = (items : #Tree, serial : Int) <- (_ : #Fail[#Fault]) -> #Node {
	expect(items, "List")
	fields = arrays.map(items.children, (item) {
		item.kind
		|> ("Field") { #Node(..expression(child(item, 1), serial), label = label(child(item, 0), serial)) }
		 & ("Spread") { #Node(..expression(child(item, 0), serial), rest = "positions") }
		 & (_) {
			expect(item, "Elem", 1)
			expression(child(item, 0), serial)
		 }
	})
	node("keys", mark(items), parts = fields)
}

branch = (s : #Tree, serial : Int) <- (_ : #Fail[#Fault]) -> #Node {
	expect(s, "Branch", 5)
	p = pattern(child(s, 0), serial)
	@if(p.form == "keys", (), invalid(s, "Expected a set pattern."))
	args = #Node(..p, guard = options.map(optional(s, 1), (v) { expression(v, serial) }))
	b = binary("branch", mark(s), args, expression(child(s, 4), serial))
	needs = arrays.map(list(s, 2), (pair) {
		v = variable(child(pair, 0), serial)
		#Node(..v, annotation = #Some(type(child(pair, 1), serial)))
	})
	#Node(..b, needs = needs, annotation = options.map(optional(s, 3), (v) { type(v, serial) }))
}

operator : (String) -> Bool =
	  (_ : "+" | "-" | "*" | "/" | "%" | "<>" | "==" | "!=" | "<" | "<=" | ">" | ">=" | "&&" | "||" | "negate") { #True() }
	& (_) { #False() }

call = (s : #Tree, serial : Int) <- (_ : #Fail[#Fault]) -> #Node {
	fn = child(s, 0)
	args = expression(child(s, 1), serial)
	@if(args.form == "keys", (), invalid(s, "Expected argument syntax."))
	@if(fn.kind == "Var" && operator(fn.text), {
		arity = @if(fn.text == "negate", 1, 2)
		@if(arrays.length(args.parts) == arity, (), invalid(s, "Invalid operator arity."))
		#Node(..args, form = "op", name = fn.text, token = token(s, fn.text, "symbol"))
	}, binary(@if(s.kind == "Call", "call", "provide"), mark(s), expression(fn, serial), args))
}

expression = (s : #Tree, serial : Int) <- (_ : #Fail[#Fault]) -> #Node {
	t = mark(s)
	s.kind
	|> (_ : "String" | "Int" | "Float") { literal(s) }
	 & ("Var") { variable(s, serial) }
	 & ("Set") { set(child(s, 0), serial) }
	 & ("Get") {
		key = child(s, 1)
		pos = key.kind == "KPos"
		n = @if(pos, literal(child(key, 0)).name, label(key, serial))
		unary("get", token(s, n, @if(pos, "int", "name")), expression(child(s, 0), serial))
	 }
	 & ("Block") {
		items = arrays.map(list(s, 0), (item) { statement(item, serial) })
		last = expression(child(s, 1), serial)
		node("block", t, parts = arrays.append(items, arrays.of(last)))
	 }
	 & ("Fn") {
		params = names(list(s, 0), serial)
		branches = arrays.map(list(s, 1), (item) { branch(item, serial) })
		@if(arrays.is_empty(branches), invalid(s, "Expected a function branch."), ())
		#Node(..node("function", t, parts = branches), parameters = params)
	 }
	 & (_ : "Call" | "Give") { call(s, serial) }
	 & ("Quote") { unary("quote", t, expression(child(s, 0), serial)) }
	 & ("Instantiate") { #Node(..expression(child(s, 0), serial), arguments = arguments(list(s, 1), serial)) }
	 & ("Macro") {
		x = unary("macro", t, set(child(s, 2), serial))
		#Node(..x, name = name(child(s, 0), serial), arguments = arguments(list(s, 1), serial))
	 }
	 & (_) { invalid(s, "'" <> s.kind <> "' is not the syntax of an expression.") }
}

statement = (s : #Tree, serial : Int) <- (_ : #Fail[#Fault]) -> #Node {
	s.kind
	|> ("Let") { binary("bind", mark(s), pattern(child(s, 0), serial), expression(child(s, 1), serial)) }
	 & ("Do") { expression(child(s, 0), serial) }
	 & ("TypeDef") {
		body = #Node(..type(child(s, 2), serial), parameters = names(list(s, 1), serial))
		unary("define", token(s, name(child(s, 0), serial), "type"), body)
	 }
	 & (_) { invalid(s, "'" <> s.kind <> "' is not the syntax of a statement.") }
}

// result checks the form required by the invocation site.
result = (s : #Tree, site : #Token, serial : Int, definitions : Bool) <- (_ : #Fail[#Fault]) -> #Node {
	@if(definitions, {
		expect(s, "List")
		items = arrays.map(s.children, (item) {
			stmt = statement(item, serial)
			stmt.form
			|> (_ : "define" | "bind" | "macro") { stmt }
			 & (_) { fail("7.1", site.at, "Expected definitions.") }
		})
		node("block", site, parts = items)
	}, expression(s, serial))
}
