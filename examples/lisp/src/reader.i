// SPDX-License-Identifier: GPL-3.0-or-later

// The reader: source text to tokens, and tokens to the values that the evaluator runs.

(
	(#Integer, #Null, #Pair, #Real, #Symbol, #Text, #Unreadable, Value) = lisp/values,
)

(
	read,
)

#Open = ()
#Close = ()
#Tick = ()
#Word = (String)
#Quoted = (String)
Token = #Open | #Close | #Tick | #Word | #Quoted

// Everything in a source text.
read = (source : String) {
	parse(tokenize(lists.from_array(strings.chars(source)), #Nil()), #Nil())
}

// Splits characters into tokens. 'found' holds the tokens so far, the last one first.
tokenize = (chars : List[String], found : List[Token]) -> List[Token] {
	chars
	|> (#Nil()) { lists.reverse(found) }
	 & (#Cons("(", rest)) { tokenize(rest, #Cons(#Open(), found)) }
	 & (#Cons(")", rest)) { tokenize(rest, #Cons(#Close(), found)) }
	 & (#Cons("'", rest)) { tokenize(rest, #Cons(#Tick(), found)) }
	 & (#Cons(";", rest)) { tokenize(skip_comment(rest), found) }
	 & (#Cons("\"", rest)) {
		(content, after) = quoted(rest, "")
		tokenize(after, #Cons(#Quoted(content), found))
	 }
	 & (#Cons(c, rest) ? strings.is_whitespace(c)) { tokenize(rest, found) }
	 & (#Cons(c, rest)) {
		(text, after) = word(rest, c)
		tokenize(after, #Cons(#Word(text), found))
	 }
}

skip_comment : (List[String]) -> List[String] =
	  (#Nil()) { #Nil() }
	& (#Cons("\n", rest)) { rest }
	& (#Cons(_, rest)) { skip_comment(rest) }

// The content of a string literal, and the characters after its closing quote.
quoted = (chars : List[String], content : String) -> (String, List[String]) {
	chars
	|> (#Nil()) { raise(#Unreadable("unterminated string")) }
	 & (#Cons("\"", rest)) { (content, rest) }
	 & (#Cons("\\", #Cons(c, rest))) { quoted(rest, content <> unescape(c)) }
	 & (#Cons(c, rest)) { quoted(rest, content <> c) }
}

unescape = ("n") { "\n" } & ("t") { "\t" } & (other : String) { other }

// Extends a word up to the next delimiter.
word = (chars : List[String], found : String) -> (String, List[String]) {
	chars
	|> (#Cons(c, rest) ? not(is_delimiter(c))) { word(rest, found <> c) }
	 & (_) { (found, chars) }
}

is_delimiter = (c : String) { strings.contains("()';\"", c) || strings.is_whitespace(c) }

// Reads one datum after another. 'found' holds those read so far, the last one first.
parse = (tokens : List[Token], found : List[Value]) -> List[Value] {
	tokens |> (#Nil()) { lists.reverse(found) } & (_) {
		(value, rest) = datum(tokens)
		parse(rest, #Cons(value, found))
	}
}

// One datum, and the tokens after it.
datum : (List[Token]) <- (#Fail[#Unreadable]) -> (Value, List[Token]) =
	  (#Nil()) { raise(#Unreadable("unexpected end of input")) }
	& (#Cons(#Open(), rest)) { elements(rest) }
	& (#Cons(#Close(), _)) { raise(#Unreadable("unexpected ')'")) }
	& (#Cons(#Tick(), rest)) {
		(value, after) = datum(rest)
		(#Pair(#Symbol("quote"), #Pair(value, #Null())), after)
	}
	& (#Cons(#Quoted(content), rest)) { (#Text(content), rest) }
	& (#Cons(#Word(text), rest)) { (atom(text), rest) }

// The rest of a list, up to its ')'.
elements : (List[Token]) <- (#Fail[#Unreadable]) -> (Value, List[Token]) =
	  (#Cons(#Close(), rest)) { (#Null(), rest) }
	& (tokens) {
		(head, after) = datum(tokens)
		(tail, rest) = elements(after)
		(#Pair(head, tail), rest)
	}

atom =
	  ("#t") { #True() }
	& ("#f") { #False() }
	& (text : String) {
		integer = strings.parse_int(text) |> options.map(#Integer)
		// 'parse_float' also reads words such as "nan", which are symbols in Scheme.
		real = strings.parse_float(text)
			|> options.filter((x) { not(math.is_nan(x) || math.is_infinite(x)) })
			|> options.map(#Real)
		integer |> options.or_else(real) |> options.default_value(#Symbol(text))
	}
