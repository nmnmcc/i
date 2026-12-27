// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(Bytes) = std/data/bytes,
	std/data/strings,
	(#None, #Some, Option) = std/options,
	std/syntax,
	std/testing,
)

(
	a_type_has_a_text,
	a_name_stands_for_a_type,
	a_constructor_takes_a_set,
	a_macro_writes_a_function_for_a_type,
	an_expression_uses_a_name,
	a_function_is_a_language,
	an_expression_replaces_a_name,
)

#Circle = (radius = Float)
#Pair = [A, B](A, B)
Shape = #Circle | "nowhere"
Page = [A](items = Array[A], next = Option[Int])
Sized = Page[Int] & (..)

text = (type : #Syntax) -> String { syntax.type_text(type) }

a_type_has_a_text = () {
	testing.equal(@text[Int](), "Int")
	testing.equal(@text[-1 | "a\n"](), "-1 | \"a\\n\"")
	testing.equal(@text[#Pair[Int, Array[String]]](), "#Pair[Int, Array[String]]")
	testing.equal(@text[(Int, name = String)](), "(Int, name = String)")
	testing.equal(@text[Int - 0](), "Int - 0")
	testing.equal(@text[(Int) -> Int](), "(...) -> ...")
	testing.equal(@text[Option[Bytes]](), "Option[Bytes]")
}

// What a type is, as a text.
form = (type : #Syntax) -> String {
	texts = (types : Array[#Syntax]) -> String { arrays.map(types, syntax.type_text) |> strings.join(", ") }
	syntax.form_of(type)
	|> (syntax.#Name(name, arguments)) { "name " <> syntax.spelling(name) <> " of " <> texts(arguments) }
	 & (syntax.#Literal(value)) { "literal " <> value.1 }
	 & (syntax.#Keys(positions, labels)) {
		labeled = arrays.map(labels, (member : (String, #Syntax)) -> String { member.0 <> " = " <> syntax.type_text(member.1) })
		"keys " <> strings.join(arrays.append(arrays.map(positions, syntax.type_text), labeled), ", ")
	 }
	 & (syntax.#Either(members)) { "either " <> texts(members) }
	 & (syntax.#Part(whole)) { "part of " <> syntax.type_text(whole) }
	 & (syntax.#Other()) { "other" }
}

a_name_stands_for_a_type = () {
	testing.equal(@form[Shape](), "either #Circle, \"nowhere\"")
	testing.equal(@form[Page[String]](), "keys items = Array[String], next = Option[Int]")
	testing.equal(@form[{ [A](A, A) }[Int]](), "keys Int, Int")
	testing.equal(@form[{ { "a" } }](), "literal a")
	testing.equal(@form[#Map[String, Int]](), "name #Map of String, Int")
	testing.equal(@form[Sized](), "part of Page[Int]")
	testing.equal(@form[Option[Shape]](), "either #None, #Some[Shape]")
	testing.equal(@form[Bytes](), "name I.Runtime.Bytes of ")
	testing.equal(@form[(Int, ..)](), "other")
}

contents = (type : #Syntax) -> String { syntax.contents(type) |> (#Some(found)) { syntax.type_text(found) } & (#None()) { "" } }

a_constructor_takes_a_set = () {
	testing.equal(@contents[#Circle](), "(radius = Float)")
	testing.equal(@contents[#Pair[Int, Shape]](), "(Int, Shape)")
	// 'std/collections/maps' does not export the constructor.
	testing.equal(@contents[#Map[String, Int]](), "")
	testing.equal(@contents[Page[Int]](), "")
}

// '@is_in[T](value)' tells whether a value is in a type.
is_in = (type : #Syntax, value : #Syntax) -> #Syntax { `{ ~value |> (_ : ~type) { #True() } & (_) { #False() } } }

a_macro_writes_a_function_for_a_type = () {
	number = arrays.length(arrays.of(1, 2))
	testing.equal(@is_in[Int - 0](number), #True())
	testing.equal(@is_in[2 | 3](number), #True())
	testing.equal(@is_in[Int - 2](number), #False())
}

uses_x = (body : #Syntax) -> Bool { syntax.mentions(body, `x) }

an_expression_uses_a_name = () {
	testing.equal(@uses_x((x : Int) { x + 1 }), #True())
	testing.equal(@uses_x((y : Int) { y + 1 }), #False())
}

// A constant in each line: a name, and an expression.
constants = (_ : String, text : String) <- (_ : #Compiler) -> #Syntax {
	lines = arrays.indexed(strings.lines(text))
	syntax.combined(arrays.map(lines, (line : (Int, String)) -> #Syntax {
		words = strings.split(line.1, ": ")
		name = arrays.at(words, 0)
		value = syntax.expression(arrays.at(words, 1), line.0 + 1, strings.length(name) + 3)
		syntax.definitions(arrays.of((syntax.var(name), value)))
	}))
}

--- constants
double: 21 * 2
twice: double * 2
--- i

a_function_is_a_language = () { testing.equal((double, twice), (42, 84)) }

// 'x' in place of 'it' in an expression.
with_it = (expression : #Syntax, x : #Syntax) -> #Syntax { syntax.replace(expression, "it", x) }

an_expression_replaces_a_name = () {
	other = 2
	testing.equal(@with_it(it + other * it, 5), 15)
	testing.equal(@with_it(other, 5), 2)
	testing.equal(@with_it({ (it : Int) { it } }(1), 5), 5)
}
