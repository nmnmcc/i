// SPDX-License-Identifier: GPL-3.0-or-later

// Import and export groups precede the definitions of a module [3.14]. An initial pair of
// parentheses can also begin a pattern or function, so look past its closing token first.

(
	(#Place) = compiler/core,
	(#Fault, fail) = compiler/faults,
	(#Reader, comma, expect, is, name, peek, position, separators, starts_function, take, token) = compiler/parser/input,
	(#Export, #Import) = compiler/syntax,
)

(
	imports,
	exports,
)

group = () <- (_ : #Reader) -> Bool {
	is("(") && token(peek().close + 1).text != "=" && not(starts_function(position(), #False()))
}

path = (prefix : String) <- (_ : #Reader, _ : #Fail[#Fault]) -> String {
	expect("/")
	full = prefix <> "/" <> name().text
	@if(is("/"), path(full), full)
}

imported = () <- (_ : #Reader, _ : #Fail[#Fault]) -> (#Place, String) {
	t = name(type = #True())
	(t.at, t.text)
}

item = () <- (_ : #Reader, _ : #Fail[#Fault]) -> #Import {
	start = peek()
	alias = @if(start.kind == "name" && peek(1).text == "=", {
		value = name().text
		expect("=")
		#Some(value)
	}, #None())
	names = @if(take("("), {
		all = comma(")", imported)
		expect("=")
		all
	}, arrays.of())
	first = name()
	#Import(at = start.at, path_at = first.at, alias = alias, names = names, path = path(first.text))
}

// imports reads an initial group that contains a module path.
imports = () <- (_ : #Reader, _ : #Fail[#Fault]) -> Array[#Import] {
	has_path = (i : Int, end : Int) -> Bool { i < end && { token(i).text == "/" || has_path(i + 1, end) } }
	@if(group() && has_path(position(), peek().close), {
		expect("(")
		result = comma(")", item)
		separators()
		result
	}, arrays.of())
}

// exports reads the names that other modules may import.
exports = () <- (_ : #Reader, _ : #Fail[#Fault]) -> Array[#Export] {
	read = (items : List[#Export]) -> List[#Export] {
		@if(is(")"), lists.reverse(items), {
			t = name(type = #True())
			open = take("(")
			@if(open, {
				expect("..")
				expect(")")
			}, ())
			@if(lists.exists(items, (previous) { previous.name == t.text }), fail("3.14", t.at, "Repeated export '" <> t.text <> "'."), ())
			all = #Cons(#Export(at = t.at, name = t.text, constructor = open), items)
			@if(take(","), read(all), lists.reverse(all))
		})
	}
	@if(group(), {
		expect("(")
		result = lists.to_array(read(#Nil()))
		expect(")")
		separators()
		result
	}, arrays.of())
}
