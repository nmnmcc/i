// SPDX-License-Identifier: GPL-3.0-or-later

// A parser that follows the grammar, function by function.

(
	(#Choice, #Class, #Optional, #Plus, #Sequence, #Star, Node, literal) = regex/syntax,
)

(
	parse,
)

// A parser takes the characters that are left, and returns a tree with the characters that it did not use.
Parsed = (Node, List[String])

parse_choice = (input : List[String]) -> Parsed {
	(left, rest) = parse_sequence(input, arrays.of())
	rest |> (#Cons("|", more)) {
		(right, end) = parse_choice(more)
		(#Choice(left, right), end)
	} & (_) { (left, rest) }
}

parse_sequence = (input : List[String], parts : Array[Node]) -> Parsed {
	input
	|> (#Cons(c, rest) ? c != "|" && c != ")") {
		(atom, after) = parse_atom(c, rest)
		(part, end) = parse_postfix(atom, after)
		parse_sequence(end, arrays.append(parts, arrays.of(part)))
	}
	 & (_) { (#Sequence(parts), input) }
}

// The first argument is the next character. The written type gives every branch the types of its names.
parse_atom : (String, List[String]) <- (#Fail[String]) -> Parsed =
	  ("(", input) {
		(inner, rest) = parse_choice(input)
		rest |> (#Cons(")", more)) { (inner, more) } & (_) { raise("missing ')'") }
	  }
	& (".", rest) { (#Class(#True(), arrays.of()), rest) }
	& ("[", #Cons("^", rest)) { parse_class(#True(), arrays.of(), rest) }
	& ("[", rest) { parse_class(#False(), arrays.of(), rest) }
	& ("\\", #Cons(c, rest)) { (literal(c), rest) }
	& ("\\", #Nil()) { raise("nothing after '\\'") }
	& (c, _ ? c == "*" || c == "+" || c == "?") { raise("nothing before '" <> c <> "'") }
	& (c, rest) { (literal(c), rest) }

parse_class = (negated : Bool, ranges : Array[(String, String)], input : List[String]) -> Parsed {
	input
	|> (#Nil()) { raise("missing ']'") }
	 & (#Cons("]", rest)) { (#Class(negated, ranges), rest) }
	 & (#Cons(low, #Cons("-", #Cons(high, rest))) ? high != "]") {
		parse_class(negated, arrays.append(ranges, arrays.of((low, high))), rest)
	 }
	 & (#Cons(c, rest)) { parse_class(negated, arrays.append(ranges, arrays.of((c, c))), rest) }
}

parse_postfix = (atom : Node, input : List[String]) -> Parsed {
	input
	|> (#Cons("*", rest)) { parse_postfix(#Star(atom), rest) }
	 & (#Cons("+", rest)) { parse_postfix(#Plus(atom), rest) }
	 & (#Cons("?", rest)) { parse_postfix(#Optional(atom), rest) }
	 & (_) { (atom, input) }
}

parse = (pattern : String) {
	(node, rest) = parse_choice(lists.from_array(strings.chars(pattern)))
	rest |> (#Nil()) { node } & (_) { raise("unmatched ')'") }
}
