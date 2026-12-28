// SPDX-License-Identifier: GPL-3.0-or-later

// The reader: source text to tokens, and tokens to the values that the evaluator runs.

(
	(
		#Integer,
		#Null,
		#Pair,
		#Real,
		#Symbol,
		#Text,
		#UnexpectedEnd,
		#UnopenedList,
		#UnterminatedString,
		ReadError,
		Value,
	) = lisp/values,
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

// read returns every datum of a source text. It raises a 'values.ReadError' for a text that is not Scheme.
read = (source : String) -> List[Value] {
	parse(tokenize(lists.from_array(strings.chars(source)), #Nil()), #Nil())
}

// tokenize splits characters into tokens. 'tokens' holds those so far, the last one first.
tokenize = (chars : List[String], tokens : List[Token]) -> List[Token] {
	chars
	|> (#Nil()) { lists.reverse(tokens) }
	 & (#Cons("(", rest)) { tokenize(rest, #Cons(#Open(), tokens)) }
	 & (#Cons(")", rest)) { tokenize(rest, #Cons(#Close(), tokens)) }
	 & (#Cons("'", rest)) { tokenize(rest, #Cons(#Tick(), tokens)) }
	 & (#Cons(";", rest)) { tokenize(skip_comment(rest), tokens) }
	 & (#Cons("\"", rest)) {
		(content, after) = read_string(rest, #Nil())
		tokenize(after, #Cons(#Quoted(content), tokens))
	 }
	 & (#Cons(c, rest) ? strings.is_whitespace(c)) { tokenize(rest, tokens) }
	 & (#Cons(c, rest)) {
		(text, after) = read_word(rest, #Cons(c, #Nil()))
		tokenize(after, #Cons(#Word(text), tokens))
	 }
}

skip_comment : (List[String]) -> List[String] =
	  (#Nil()) { #Nil() }
	& (#Cons("\n", rest)) { rest }
	& (#Cons(_, rest)) { skip_comment(rest) }

// read_string returns the content of a string literal, and the characters after its closing quote. 'content' holds the
// characters so far, the last one first.
read_string = (chars : List[String], content : List[String]) -> (String, List[String]) {
	chars
	|> (#Nil()) { raise(#UnterminatedString()) }
	 & (#Cons("\"", rest)) { (joined(content), rest) }
	 & (#Cons("\\", #Cons(c, rest))) { read_string(rest, #Cons(unescape(c), content)) }
	 & (#Cons(c, rest)) { read_string(rest, #Cons(c, content)) }
}

unescape = ("n") { "\n" } & ("t") { "\t" } & (other : String) { other }

// read_word returns the word that goes on up to the next delimiter, and the characters after it. 'word' holds its
// characters so far, the last one first.
read_word = (chars : List[String], word : List[String]) -> (String, List[String]) {
	chars
	|> (#Cons(c, rest) ? not(is_delimiter(c))) { read_word(rest, #Cons(c, word)) }
	 & (_) { (joined(word), chars) }
}

// joined returns the text of characters that are held the last one first.
joined = (reversed : List[String]) -> String { strings.concat(lists.to_array(lists.reverse(reversed))) }

is_delimiter = (c : String) -> Bool { strings.contains("()';\"", c) || strings.is_whitespace(c) }

// parse reads one datum after another. 'data' holds those read so far, the last one first.
parse = (tokens : List[Token], data : List[Value]) -> List[Value] {
	tokens
	|> (#Nil()) { lists.reverse(data) }
	 & (_) {
		(value, rest) = datum(tokens)
		parse(rest, #Cons(value, data))
	 }
}

// datum returns one datum, and the tokens after it.
datum : (List[Token]) <- (#Fail[ReadError]) -> (Value, List[Token]) =
	  (#Nil()) { raise(#UnexpectedEnd()) }
	& (#Cons(#Open(), rest)) { elements(rest, #Nil()) }
	& (#Cons(#Close(), _)) { raise(#UnopenedList()) }
	& (#Cons(#Tick(), rest)) {
		(value, after) = datum(rest)
		(#Pair(#Symbol("quote"), #Pair(value, #Null())), after)
	}
	& (#Cons(#Quoted(content), rest)) { (#Text(content), rest) }
	& (#Cons(#Word(text), rest)) { (atom(text), rest) }

// elements returns the rest of a list, up to its ')'. 'heads' holds its elements so far, the last one first.
elements : (List[Token], List[Value]) <- (#Fail[ReadError]) -> (Value, List[Token]) =
	  (#Cons(#Close(), rest), heads) { (values.from_list(lists.reverse(heads)), rest) }
	& (tokens, heads) {
		(head, after) = datum(tokens)
		elements(after, #Cons(head, heads))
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
