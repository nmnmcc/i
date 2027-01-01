// SPDX-License-Identifier: GPL-3.0-or-later

// The scanner reads a module, a macro input, or a document that is still being edited [3.1–3.5].
// The parser and formatter use the same tokens. Only the treatment of comments and separators differs.

(
	(#Place) = compiler/core,
	(#Fault, fail) = compiler/faults,
	(code, digit, end_of_string) = compiler/literals,
)

(
	Kind,
	#Token(..),
	scan,
	written,
	partial,
)

// Kind distinguishes names, type names, ignored names, literals, and punctuation.
Kind = "name" | "ignored" | "type" | "int" | "float" | "string" | "symbol" | "comment" | "end"

// A #Token has its original spelling and its first position. For an opening bracket, 'close' is the index
// of its closing bracket. For any other token it is zero.
#Token = (kind = Kind, text = String, at = #Place, close = Int)

#Input = (source = String, layout = Bool, partial = Bool)

// A closing bracket leaves its index in the reversed stream for its matching opener.
#Output = (count = Int, reversed = List[#Token | Int], open = List[#Token])

// scan returns the tokens of a file, including the statement separators implied by line breaks.
scan = (file : Int, source : String) <- (_ : #Fail[#Fault]) -> Array[#Token] {
	tokens(file, #Input(source = source, layout = #False(), partial = #False()))
}

// written keeps comments and only the separators that appear in the text.
written = (file : Int, source : String) <- (_ : #Fail[#Fault]) -> Array[#Token] {
	tokens(file, #Input(source = source, layout = #True(), partial = #False()))
}

// partial keeps usable bracket pairs in unfinished input, for editor queries.
partial = (file : Int, source : String) <- (_ : #Fail[#Fault]) -> Array[#Token] {
	tokens(file, #Input(source = source, layout = #False(), partial = #True()))
}

tokens = (file : Int, input : #Input) <- (_ : #Fail[#Fault]) -> Array[#Token] {
	start = @if(code(input.source, 0) == 65279, 1, 0)
	empty = #Output(count = 0, reversed = #Nil(), open = #Nil())
	out = read(input, start, #Place(file = file, line = 1, column = 1), empty)
	last = out.count - 1
	ends = lists.map(out.open, (_) { last })
	lists.to_array(forward(out.reversed, ends, #Nil()))
}

// Reading backwards visits each closing bracket before its opener. Match them with a stack and reverse
// the tokens in the same pass. An unfinished pair in an editor ends at the last token.
forward = (rest : List[#Token | Int], ends : List[Int], items : List[#Token]) -> List[#Token] {
	rest
	|> (#Nil()) { items }
	 & (#Cons(index : Int, more)) { forward(more, #Cons(index, ends), items) }
	 & (#Cons(token : #Token, more) ? opens(token.text)) {
		ends
		|> (#Cons(index, outer)) { forward(more, outer, #Cons(#Token(..token, close = index), items)) }
		 & (#Nil()) { panic("Missing closing bracket index.") }
	 }
	 & (#Cons(token : #Token, more)) { forward(more, ends, #Cons(token, items)) }
}

lower = (c : Int) -> Bool { c >= 97 && c <= 122 }
upper = (c : Int) -> Bool { c >= 65 && c <= 90 }
word = (c : Int) -> Bool { lower(c) || upper(c) || digit(c) || c == 95 }

name_end = (text : String, index : Int, type : Bool, at : #Place) <- (_ : #Fail[#Fault]) -> Int {
	c = code(text, index)
	c
	|> (_ ? not(word(c))) { index }
	 & (95 ? type) { fail("3.2", at, "A type name cannot contain '_'.") }
	 & (_ ? not(type) && upper(c)) { fail("3.2", at, "A value name cannot contain an uppercase letter.") }
	 & (_) { name_end(text, index + 1, type, at) }
}

digits = (text : String, index : Int) -> Int {
	@if(digit(code(text, index)), digits(text, index + 1), index)
}

exponent = (text : String, index : Int, at : #Place) <- (_ : #Fail[#Fault]) -> Int {
	@if(code(text, index) != 101, index, {
		start = @if(code(text, index + 1) == 45, index + 2, index + 1)
		@if(digit(code(text, start)), digits(text, start), fail("3.2", at, "Expected an exponent."))
	})
}

number = (text : String, start : Int, at : #Place, previous : String) <- (_ : #Fail[#Fault]) -> (Kind, Int) {
	end = digits(text, start)
	// Each position in a sequence of key accesses, such as t.0.1, is an integer.
	decimal = previous != "." && code(text, end) == 46 && digit(code(text, end + 1))
	next = @if(decimal, exponent(text, digits(text, end + 1), at), end)
	@if(decimal && options.is_none(strings.parse_float(strings.slice(text, start, next - start))), fail("3.2", at, "Float out of range."), ())
	@if(word(code(text, next)), fail("3.2", at, "A name cannot immediately follow a number."), ())
	(@if(decimal, "float", "int"), next)
}

pair : (String) -> Bool =
	  (_ : ".." | "->" | "<-" | "|>" | "<=" | ">=" | "==" | "!=" | "&&" | "||" | "<>") { #True() }
	& (_) { #False() }

token_at = (input : #Input, start : Int, at : #Place, last : String) <- (_ : #Fail[#Fault]) -> (Kind, Int) {
	text = input.source
	c = code(text, start)
	next = code(text, start + 1)
	c
	|> (35 ? not(input.partial) && not(upper(next))) { fail("3.2", at, "Expected an uppercase letter after '#'.") }
	 & (_ ? c == 35 || upper(c)) { ("type", name_end(text, start + 1, #True(), at)) }
	 & (95 ? word(next) && not(lower(next))) { fail("3.2", at, "Expected a lowercase letter after '_'.") }
	 & (95) { ("ignored", name_end(text, start + 1, #False(), at)) }
	 & (_ ? lower(c)) { ("name", name_end(text, start + 1, #False(), at)) }
	 & (_ ? digit(c)) { number(text, start, at, last) }
	 & (34) { ("string", end_of_string(text, start, at)) }
	 & (_ ? pair(strings.slice(text, start, 2))) { ("symbol", start + 2) }
	 & (_ ? strings.contains("=:;,.?|&@~(){}[]+-*/%<>`", strings.at(text, start))) { ("symbol", start + 1) }
	 & (_) { fail("3.1", at, "Invalid character.") }
}

opens : (String) -> Bool = (_ : "(" | "[" | "{") { #True() } & (_) { #False() }

closes : (String) -> Bool = (_ : ")" | "]" | "}") { #True() } & (_) { #False() }

matches = (left : String, right : String) -> Bool {
	{ left == "(" && right == ")" } || { left == "[" && right == "]" } || { left == "{" && right == "}" }
}

append = (out : #Output, token : #Token) -> #Output {
	#Output(..out, count = out.count + 1, reversed = #Cons(token, out.reversed))
}

close = (out : #Output, token : #Token, partial : Bool) <- (_ : #Fail[#Fault]) -> #Output {
	out.open
	|> (#Nil()) { @if(partial, out, fail("3.5", token.at, "Unmatched closing bracket.")) }
	 & (#Cons(left, rest)) {
		paired = #Output(..out, open = rest, reversed = #Cons(out.count, out.reversed))
		@if(matches(left.text, token.text), paired, {
			@if(partial, close(paired, token, partial), fail("3.5", token.at, "Mismatched brackets."))
		})
	 }
}

separates = (out : #Output, token : #Token) -> Bool {
	can_start = token.kind != "symbol" || opens(token.text) || token.text == "@" || token.text == "~" || token.text == "`"
	in_block = out.open |> (#Nil()) { #True() } & (#Cons(open, _)) { open.text == "{" }
	out.reversed
	|> (#Cons(last : #Token, _)) {
		can_start && in_block && last.at.line < token.at.line && { last.kind != "symbol" || closes(last.text) }
	}
	 & (_) { #False() }
}

add = (input : #Input, output : #Output, token : #Token) <- (_ : #Fail[#Fault]) -> #Output {
	out = @if(not(input.layout) && separates(output, token), append(output, #Token(..token, kind = "symbol", text = ";")), output)
	before = token.text
		|> (text ? opens(text)) { #Output(..out, open = #Cons(token, out.open)) }
		 & (text ? closes(text)) { close(out, token, input.partial) }
		 & (_) { out }
	append(before, token)
}

comment_end = (text : String, index : Int) -> Int {
	code(text, index) |> (_ : -1 | 10) { index } & (_) { comment_end(text, index + 1) }
}

trim = (text : String, end : Int) -> Int {
	code(text, end - 1) |> (_ : 9 | 13 | 32) { trim(text, end - 1) } & (_) { end }
}

read = (input : #Input, index : Int, at : #Place, out : #Output) <- (_ : #Fail[#Fault]) -> #Output {
	text = input.source
	code(text, index)
	|> (-1) {
		out.open
		|> (#Cons(token, _) ? not(input.partial)) { fail("3.5", token.at, "Unclosed bracket.") }
		 & (_) { append(out, #Token(kind = "end", text = "", at = at, close = 0)) }
	}
	 & (_ : 9 | 32) { read(input, index + 1, #Place(..at, column = at.column + 1), out) }
	 & (13 ? code(text, index + 1) == 10) { read(input, index + 1, at, out) }
	 & (10) { read(input, index + 1, #Place(..at, line = at.line + 1, column = 1), out) }
	 & (47 ? code(text, index + 1) == 47) {
		end = comment_end(text, index + 2)
		next = @if(input.layout, {
			comment = strings.slice(text, index, trim(text, end) - index)
			append(out, #Token(kind = "comment", text = comment, at = at, close = 0))
		}, out)
		read(input, end, at, next)
	 }
	 & (_) {
		last = out.reversed |> (#Cons(token : #Token, _)) { token.text } & (_) { "" }
		(kind, end) = token_at(input, index, at, last)
		token = #Token(kind = kind, text = strings.slice(text, index, end - index), at = at, close = 0)
		read(input, end, #Place(..at, column = at.column + end - index), add(input, out, token))
	 }
}
