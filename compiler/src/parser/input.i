// SPDX-License-Identifier: GPL-3.0-or-later

// A parser reads a fixed array of tokens with a private cursor. Looking past the last token
// always returns the end token. Bracket indices let it look past an entire parenthesized list.

(
	(#Fault, fail) = compiler/faults,
	(#Node, node) = compiler/syntax,
	(#Token) = compiler/tokens,
)

(
	#Reader,
	read,
	position,
	token,
	peek,
	is,
	take,
	next,
	expect,
	separators,
	name,
	qualified,
	type_name,
	literal,
	constant,
	starts_function,
	comma,
	enter,
)

// A #Reader holds the tokens and the position of the next one.
#Reader = (items = Array[#Token], get = () -> Int, put = (Int) -> ())

// read gives 'body' a fresh cursor at the first token.
read = [A, N](items : Array[#Token], body : () <- (..N, #Reader) -> A) -> A {
	states.cell(0, (get, put, _) { body() <- (#Reader(items = items, get = get, put = put)) })
}

// position returns the index of the next token.
position = () <- (reader : #Reader) -> Int { reader.get() }

// token reads at an absolute index.
token = (index : Int) <- (reader : #Reader) -> #Token {
	last = arrays.length(reader.items) - 1
	arrays.at(reader.items, @if(index < last, index, last))
}

// peek looks ahead without consuming a token.
peek = (offset : Int = 0) <- (_ : #Reader) -> #Token { token(position() + offset) }

// is tests the next token by spelling.
is = (text : String) <- (_ : #Reader) -> Bool { peek().text == text }

// take consumes the next token if it matches.
take = (text : String) <- (reader : #Reader) -> Bool {
	@if(is(text), {
		reader.put(position() + 1)
		#True()
	}, #False())
}

// next consumes a token.
next = () <- (reader : #Reader, _ : #Fail[#Fault]) -> #Token {
	t = peek()
	@if(t.kind == "end", fail("3.5", t.at, "Unexpected end of file."), reader.put(position() + 1))
	t
}

// expect requires a particular spelling.
expect = (text : String) <- (_ : #Reader, _ : #Fail[#Fault]) -> () {
	@if(take(text), (), fail("3.5", peek().at, "Expected '" <> text <> "', found '" <> peek().text <> "'."))
}

// separators consumes consecutive statement separators.
separators = () <- (_ : #Reader) -> () { @if(take(";"), separators(), ()) }

// name reads a name of an allowed kind.
name = (type : Bool = #False(), ignore : Bool = #False()) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Token {
	t = next()
	@if(t.kind == "name" || { type && t.kind == "type" } || { ignore && t.kind == "ignored" }, t, fail("3.5", t.at, "Expected a name."))
}

// qualified recognizes the name of a type in another module.
qualified = () <- (_ : #Reader) -> Bool { peek().kind == "name" && peek(1).text == "." && peek(2).kind == "type" }

// type_name reads a type name with an optional module qualifier.
type_name = () <- (_ : #Reader, _ : #Fail[#Fault]) -> #Token {
	t = next()
	t.kind
	|> ("type") { t }
	 & ("name" ? take(".") && peek().kind == "type") { #Token(..t, text = t.text <> "." <> next().text, kind = "type") }
	 & (_) { fail("3.5", t.at, "Expected a type name.") }
}

// literal checks the first token of a literal, including a possible sign.
literal = () <- (_ : #Reader) -> Bool {
	peek().kind |> (_ : "int" | "float" | "string") { #True() } & (_) { is("-") }
}

// constant reads a literal. Check the integer range after reading its sign [3.2].
constant = () <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	minus = take("-")
	t = next()
	@if(minus && t.kind != "int" && t.kind != "float", fail("3.5", t.at, "Expected a number."), ())
	spelling = @if(minus, "-" <> t.text, t.text)
	value = @if(t.kind != "int", spelling, {
		strings.parse_int(spelling)
		|> (#Some(number)) { show(number) }
		 & (#None()) { fail("3.2", t.at, "Integer out of range.") }
	})
	node("literal", #Token(..t, text = value), value)
}

// starts_function looks beyond both the parameters and the services of a function.
starts_function = (index : Int, in_type : Bool) <- (_ : #Reader) -> Bool {
	open = token(index)
	@if(open.text != "(", #False(), {
		after = open.close + 1
		end = @if(token(after).text == "<-" && token(after + 1).text == "(", token(after + 1).close + 1, after)
		s = token(end).text
		s == "->" || { not(in_type) && s == "{" }
	})
}

// comma reads the items before a closing delimiter. A final comma is optional.
comma = [A, N](end : String, item : () <- (..N) -> A, required : Bool = #False()) <- (_ : #Reader, _ : #Fail[#Fault]) -> Array[A] {
	more = (items : List[A]) -> List[A] {
		all = #Cons(item(), items)
		@if(take(",") && not(is(end)), more(all), all)
	}
	items = @if(required || not(is(end)), more(#Nil()), #Nil())
	expect(end)
	lists.to_array(lists.reverse(items))
}

// enter checks the nesting depth at the start of a subexpression.
enter = (depth : Int) <- (_ : #Reader, _ : #Fail[#Fault]) -> Int {
	@if(depth >= 512, fail("3.5", peek().at, "Expression nested too deeply."), depth + 1)
}
