// SPDX-License-Identifier: GPL-3.0-or-later

// Parses a regular expression, with a function for each rule of the grammar.

(
	(#Choice, #Class, #Optional, #Plus, #Sequence, #Star, Node) = regex/syntax,
)

(
	#Unclosed(..),
	#Unopened(..),
	#NothingToRepeat(..),
	#TrailingBackslash(..),
	ParseError,
	parse,
	describe,
)

// #Unclosed says that a group or a class of characters lacks its closing character.
#Unclosed = (closing = ")" | "]")

// #Unopened says that a ')' closes a group that no '(' has opened.
#Unopened = ()

// #NothingToRepeat says that nothing comes before a repetition.
#NothingToRepeat = (operator = "*" | "+" | "?")

// #TrailingBackslash says that no character follows a '\'.
#TrailingBackslash = ()

// ParseError is why a pattern is not a regular expression.
ParseError = #Unclosed | #Unopened | #NothingToRepeat | #TrailingBackslash

// Parsed is a tree, with the characters that its parser did not use.
Parsed = (Node, List[String])

// parse returns the syntax tree of 'pattern', and raises a 'ParseError' if it is not a regular expression.
parse = (pattern : String) -> Node {
	(node, rest) = parse_choice(lists.from_array(strings.chars(pattern)))
	rest |> (#Nil()) { node } & (_) { raise(#Unopened()) }
}

// describe returns what is wrong with a pattern, for a message.
describe : (ParseError) -> String =
	  (#Unclosed(closing)) { "missing '" <> closing <> "'" }
	& (#Unopened()) { "unmatched ')'" }
	& (#NothingToRepeat(operator)) { "nothing before '" <> operator <> "'" }
	& (#TrailingBackslash()) { "nothing after '\\'" }

parse_choice = (input : List[String]) -> Parsed {
	(first, rest) = parse_sequence(input, #Nil())
	rest
	|> (#Cons("|", more)) {
		(second, end) = parse_choice(more)
		(#Choice(first = first, second = second), end)
	}
	 & (_) { (first, rest) }
}

// parse_sequence parses one part after another. 'parts' holds those so far, the last one first.
parse_sequence = (input : List[String], parts : List[Node]) -> Parsed {
	input
	|> (#Cons(c, rest) ? c != "|" && c != ")") {
		(atom, after) = parse_atom(c, rest)
		(part, end) = parse_postfix(atom, after)
		parse_sequence(end, #Cons(part, parts))
	}
	 & (_) { (#Sequence(lists.to_array(lists.reverse(parts))), input) }
}

// parse_atom parses what starts with its first argument, a character. The written type gives every branch the types of
// its names.
parse_atom : (String, List[String]) <- (#Fail[ParseError]) -> Parsed =
	  ("(", input) {
		(inner, rest) = parse_choice(input)
		rest |> (#Cons(")", more)) { (inner, more) } & (_) { raise(#Unclosed(closing = ")")) }
	  }
	& (".", rest) { (#Class(negated = #True(), ranges = arrays.of()), rest) }
	& ("[", #Cons("^", rest)) { parse_class(negated = #True(), #Nil(), rest) }
	& ("[", rest) { parse_class(negated = #False(), #Nil(), rest) }
	& ("\\", #Cons(c, rest)) { (syntax.literal(c), rest) }
	& ("\\", #Nil()) { raise(#TrailingBackslash()) }
	& (operator : "*" | "+" | "?", _) { raise(#NothingToRepeat(operator = operator)) }
	& (c, rest) { (syntax.literal(c), rest) }

// parse_class parses a class of characters after its '[' or '[^'. 'ranges' holds those so far, the last one first.
parse_class = (negated : Bool, ranges : List[(low = String, high = String)], input : List[String]) -> Parsed {
	input
	|> (#Nil()) { raise(#Unclosed(closing = "]")) }
	 & (#Cons("]", rest)) { (#Class(negated = negated, ranges = lists.to_array(lists.reverse(ranges))), rest) }
	 & (#Cons(low, #Cons("-", #Cons(high, rest))) ? high != "]") {
		parse_class(negated, #Cons((low = low, high = high), ranges), rest)
	 }
	 & (#Cons(c, rest)) { parse_class(negated, #Cons((low = c, high = c), ranges), rest) }
}

parse_postfix = (atom : Node, input : List[String]) -> Parsed {
	input
	|> (#Cons("*", rest)) { parse_postfix(#Star(atom), rest) }
	 & (#Cons("+", rest)) { parse_postfix(#Plus(atom), rest) }
	 & (#Cons("?", rest)) { parse_postfix(#Optional(atom), rest) }
	 & (_) { (atom, input) }
}
