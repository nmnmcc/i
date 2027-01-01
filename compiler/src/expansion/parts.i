// SPDX-License-Identifier: GPL-3.0-or-later

// Validate the fields of a returned syntax tree [7.1]. A macro can
// construct #Syntax values directly, so inspect every part before use.

(
	(#Fault, fail) = compiler/faults,
	(#Tree) = compiler/quotation,
	(#Node, node) = compiler/syntax,
	(#Token, Kind) = compiler/tokens,
)

(
	invalid,
	expect,
	child,
	list,
	optional,
	name,
	names,
	label,
	token,
	mark,
	literal,
	variable,
)

// invalid reports an error at the location supplied by the macro.
invalid = (s : #Tree, text : String) <- (_ : #Fail[#Fault]) -> Never {
	fail("7.1", options.or_panic(s.at), text)
}

// expect checks a constructor and, for a fixed tuple, its arity.
expect = (s : #Tree, kind : String, count : Int = -1) <- (_ : #Fail[#Fault]) -> () {
	n = arrays.length(s.children)
	@if(s.kind == kind && { count < 0 || count == n }, (), {
		invalid(s, "Invalid syntax. Expected " <> kind <> ", received " <> s.kind <> " with " <> show(n) <> " children.")
	})
}

// child checks that a part exists before returning it.
child = (s : #Tree, index : Int) <- (_ : #Fail[#Fault]) -> #Tree {
	arrays.get(s.children, index)
	|> (#Some(value)) { value }
	 & (#None()) { invalid(s, "Missing part of '" <> s.kind <> "'.") }
}

// list reads one list of syntax values.
list = (s : #Tree, index : Int) <- (_ : #Fail[#Fault]) -> Array[#Tree] {
	items = child(s, index)
	expect(items, "List")
	items.children
}

// optional checks both alternatives of an optional field.
optional = (s : #Tree, index : Int) <- (_ : #Fail[#Fault]) -> Option[#Tree] {
	item = child(s, index)
	@if(item.kind == "None", {
		expect(item, "None", 0)
		#None()
	}, {
		expect(item, "Some", 1)
		#Some(child(item, 0))
	})
}

// name replaces a template binder's marker with this expansion's serial number.
name = (s : #Tree, serial : Int) <- (_ : #Fail[#Fault]) -> String {
	text = s.text
	@if(regex.is_match(text, "^[a-zA-Z0-9_#~./?]+\\z"), (), invalid(s, "Invalid name '" <> text <> "'."))
	@if(strings.ends_with(text, "#?"), strings.take(text, strings.length(text) - 1) <> show(serial), text)
}

// names reads type parameters in declaration order.
names = (items : Array[#Tree], serial : Int) <- (_ : #Fail[#Fault]) -> Array[String] {
	arrays.map(items, (s) { name(s, serial) })
}

// label checks a key, which has a stricter spelling than a generated name.
label = (s : #Tree, serial : Int) <- (_ : #Fail[#Fault]) -> String {
	key = name(s, serial)
	@if(regex.is_match(key, "^[a-z][a-z0-9_]*\\z"), key, invalid(s, "Expected a label."))
}

// token attaches a validated spelling to a returned source position.
token = (s : #Tree, text : String, kind : Kind) -> #Token {
	#Token(at = options.or_panic(s.at), text = text, kind = kind, close = 0)
}

// mark provides the location of a compound expression.
mark = (s : #Tree) -> #Token { token(s, s.kind, "symbol") }

// literal checks and normalizes numeric text. Retain the original token
// for strings, including embedded zeros and escape sequences.
literal = (s : #Tree) <- (_ : #Fail[#Fault]) -> #Node {
	t = s.kind
		|> ("String") { options.or_panic(s.literal) }
		 & ("Float") {
			strings.parse_float(strings.trim_start(s.text))
			|> (#Some(n) ? not(math.is_infinite(n)) && not(math.is_nan(n))) { token(s, show(n), "float") }
			 & (_) { invalid(s, "Invalid floating-point literal.") }
		 }
		 & (_) {
			expect(s, "Int", 0)
			strings.parse_int(strings.trim_start(s.text))
			|> (#Some(n)) { token(s, show(n), "int") }
			 & (_) { invalid(s, "Invalid numeric literal.") }
		 }
	node("literal", t, t.text)
}

// variable marks a generated variable so it can denote a qualified definition.
variable = (s : #Tree, serial : Int) <- (_ : #Fail[#Fault]) -> #Node {
	n = name(s, serial)
	c = strings.code_at(n, 0)
	kind = @if(c == 35 || { c >= 65 && c <= 90 }, "type", @if(c == 95, "ignored", "name"))
	#Node(..node("var", token(s, n, kind), n), generated = #True())
}
