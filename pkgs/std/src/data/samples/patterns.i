// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Texts that a regular expression matches, for 'std/data/samples'. Not for other packages: import 'std/data/samples'.

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	(if, not) = std/core,
	std/data/math,
	std/data/strings,
	(raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Random) = std/system/random,
)

(
	#Unsupported(..),
	matching,
)

// What only looks at the text around a match, such as '\b' or '(?!x)', is left out, so the caller checks what it gets.

// An #Unsupported says what a pattern has that nothing is made for.
#Unsupported = (construct = String)

// The codes of characters from 'low' to 'high', both included.
Range = (low = Int, high = Int)

// A part of a pattern. A class holds the codes that one character can have, and '#Start' and '#End' are anchors.
Part = #Class | #Sequence | #Choice | #Repetition | #Start | #End

#Class = (Array[Range])
#Sequence = (Array[Part])
#Choice = (Array[Part])
#Repetition = (Part, least = Int, most = Option[Int])
#Start = ()
#End = ()

// A part, and the input that follows it.
Parse = (Part, List[String])

// matching returns a text that the pattern matches. 'around' makes what is before and after the match, where the
// pattern allows it, and 'continues' decides whether a part that can occur any number of times occurs once more. It
// raises '#Unsupported' for a pattern that has what nothing is made for.
matching = (
	pattern   : String,
	around    : () <- (#Random) -> String,
	continues : () <- (#Random) -> Bool,
) <- (_ : #Random, _ : #Fail[#Unsupported]) -> String {
	(whole, rest) = parse_choice(lists.from_array(strings.chars(pattern)))
	@if(lists.is_empty(rest), (), refuse("a ')' without a '('"))
	chosen = whole
		|> (#Choice(cases)) { random.pick(cases) }
		 & (other) { other }
	parts = chosen
		|> (#Sequence(parts)) { parts }
		 & (other) { arrays.of(other) }
	before = arrays.first(parts) |> (#Some(#Start())) { "" } & (_) { around() }
	after = arrays.last(parts) |> (#Some(#End())) { "" } & (_) { around() }
	before <> write(#Sequence(parts), continues) <> after
}

refuse = (construct : String) <- (_ : #Fail[#Unsupported]) -> Never { raise(#Unsupported(construct = construct)) }

write = (part : Part, continues : () <- (#Random) -> Bool) <- (_ : #Random) -> String {
	part
	|> (#Class(ranges)) {
		(low, high) = random.pick(ranges)
		strings.from_codes(arrays.of(random.int(low, high + 1)))
	}
	 & (#Sequence(parts)) { arrays.map(parts, (inner) { write(inner, continues) }) |> strings.join("") }
	 & (#Choice(cases)) { write(random.pick(cases), continues) }
	 & (#Repetition(inner, least = least, most = most)) { repeat(inner, least, most, continues) }
	 & (_ : #Start | #End) { "" }
}

repeat = (
	part      : Part,
	least     : Int,
	most      : Option[Int],
	continues : () <- (#Random) -> Bool,
	count     : Int = 0,
	texts     : List[String] = #Nil(),
) <- (_ : #Random) -> String {
	full = most |> (#Some(bound)) { count >= bound } & (#None()) { #False() }
	@if(
		count < least || { not(full) && continues() },
		repeat(part, least, most, continues, count = count + 1, texts = #Cons(write(part, continues), texts)),
		strings.join(arrays.reverse(lists.to_array(texts)), ""),
	)
}

// ---- The parser ----

// The alternatives that '|' divides.
parse_choice = (input : List[String], cases : List[Part] = #Nil()) -> Parse {
	(first, rest) = parse_sequence(input)
	rest
	|> (#Cons("|", others)) { parse_choice(others, cases = #Cons(first, cases)) }
	 & (_) { (choice(#Cons(first, cases)), rest) }
}

// The part of alternatives that were read from the last to the first.
choice : (List[Part]) -> Part =
	  (#Cons(alternative, #Nil())) { alternative }
	& (cases) { #Choice(arrays.reverse(lists.to_array(cases))) }

// The atoms, each with how often it occurs, up to a '|', a ')', or the end.
parse_sequence = (input : List[String], parts : List[Part] = #Nil()) -> Parse {
	input
	|> (#Cons(char, rest) ? char != "|" && char != ")") {
		(atom, after) = parse_atom(char, rest)
		(part, left) = parse_repetition(atom, after)
		parse_sequence(left, parts = #Cons(part, parts))
	}
	 & (_) { (#Sequence(arrays.reverse(lists.to_array(parts))), input) }
}

parse_atom : (String, List[String]) <- (#Fail[#Unsupported]) -> Parse =
	  ("(", #Cons("?", rest)) { parse_special(rest) }
	& ("(", rest) { parse_group(rest) }
	& (".", rest) { (#Class(any_ranges), rest) }
	& ("^", rest) { (#Start(), rest) }
	& ("$", rest) { (#End(), rest) }
	& ("[", #Cons("^", rest)) {
		(ranges, left) = parse_class(rest)
		(#Class(complement(ranges)), left)
	}
	& ("[", rest) {
		(ranges, left) = parse_class(rest)
		(#Class(ranges), left)
	}
	& ("\\", #Cons(char, rest) ? strings.contains("bBAzZG", char)) { (empty_sequence, rest) }
	& ("\\", rest) {
		(ranges, left) = parse_escape(rest)
		(#Class(ranges), left)
	}
	& (char, rest) { (#Class(single_range(char)), rest) }

parse_group = (input : List[String]) -> Parse {
	(part, rest) = parse_choice(input)
	rest |> (#Cons(")", left)) { (part, left) } & (_) { refuse("a '(' without a ')'") }
}

// What follows '(?'.
parse_special : (List[String]) <- (#Fail[#Unsupported]) -> Parse =
	  (#Cons(":", rest)) { parse_group(rest) }
	& (#Cons("=", rest)) { (empty_sequence, parse_group(rest).1) }
	& (#Cons("!", rest)) { (empty_sequence, parse_group(rest).1) }
	& (#Cons("<", #Cons("=", rest))) { (empty_sequence, parse_group(rest).1) }
	& (#Cons("<", #Cons("!", rest))) { (empty_sequence, parse_group(rest).1) }
	& (#Cons("<", rest)) { parse_group(skip_past(rest, ">")) }
	& (#Cons("'", rest)) { parse_group(skip_past(rest, "'")) }
	& (#Cons(char, rest) ? strings.contains("imnsx-", char)) { parse_special(rest) }
	& (#Cons(")", rest)) { (empty_sequence, rest) }
	& (_) { refuse("a group of an unknown kind") }

// What is left after the next 'end'.
skip_past = (input : List[String], end : String) -> List[String] {
	input
	|> (#Cons(char, rest)) { @if(char == end, rest, skip_past(rest, end)) }
	 & (#Nil()) { refuse("no " <> end) }
}

// How often the part before it occurs. A '?' after that changes only which match is found first.
parse_repetition = (part : Part, input : List[String]) -> Parse {
	repetition = (least : Int, most : Option[Int], rest : List[String]) {
		(#Repetition(part, least = least, most = most), rest |> (#Cons("?", left)) { left } & (_) { rest })
	}
	input
	|> (#Cons("*", rest)) { repetition(0, #None(), rest) }
	 & (#Cons("+", rest)) { repetition(1, #None(), rest) }
	 & (#Cons("?", rest)) { repetition(0, #Some(1), rest) }
	 & (#Cons("{", rest)) {
		parse_number(rest)
		|> ((#Some(least), #Cons("}", left))) { repetition(least, #Some(least), left) }
		 & ((#Some(least), #Cons(",", others))) {
			parse_number(others) |> ((most, #Cons("}", left))) { repetition(least, most, left) } & (_) { (part, input) }
		 }
		 & ((#None(), #Cons(",", others))) {
			parse_number(others)
			|> ((#Some(most), #Cons("}", left))) { repetition(0, #Some(most), left) }
			 & (_) { (part, input) }
		 }
		 & (_) { (part, input) }
	 }
	 & (_) { (part, input) }
}

parse_number = (input : List[String], digits : String = "") -> (Option[Int], List[String]) {
	input
	|> (#Cons(char, rest) ? strings.is_digit(char)) { parse_number(rest, digits = digits <> char) }
	 & (_) { (strings.parse_int(digits), input) }
}

// What follows '['. A ']' that comes first is a character of the class.
parse_class = (input : List[String], ranges : List[Range] = #Nil()) -> (Array[Range], List[String]) {
	input
	|> (#Nil()) { refuse("a '[' without a ']'") }
	 & (#Cons("]", rest) ? not(lists.is_empty(ranges))) { (arrays.reverse(lists.to_array(ranges)), rest) }
	 & (#Cons(char, rest)) {
		(low, after) = @if(char == "\\", parse_escape(rest), (single_range(char), rest))
		after
		|> (#Cons("-", #Cons(end, others)) ? end != "]" && arrays.length(low) == 1) {
			(high, left) = @if(end == "\\", parse_escape(others), (single_range(end), others))
			parse_class(left, ranges = #Cons(range(arrays.at(low, 0).low, arrays.at(high, 0).high), ranges))
		}
		 & (_) { parse_class(after, ranges = arrays.fold(low, ranges, (all, one) { #Cons(one, all) })) }
	 }
}

// What follows '\'.
parse_escape : (List[String]) <- (#Fail[#Unsupported]) -> (Array[Range], List[String]) =
	  (#Cons("d", rest)) { (digit_ranges, rest) }
	& (#Cons("w", rest)) { (word_ranges, rest) }
	& (#Cons("s", rest)) { (white_space_ranges, rest) }
	& (#Cons("D", rest)) { (complement(digit_ranges), rest) }
	& (#Cons("W", rest)) { (complement(word_ranges), rest) }
	& (#Cons("S", rest)) { (complement(white_space_ranges), rest) }
	& (#Cons("t", rest)) { (single_range("\t"), rest) }
	& (#Cons("n", rest)) { (single_range("\n"), rest) }
	& (#Cons("r", rest)) { (single_range("\r"), rest) }
	& (#Cons(char, _) ? strings.is_letter(char) || strings.is_digit(char)) { refuse("'\\" <> char <> "'") }
	& (#Cons(char, rest)) { (single_range(char), rest) }
	& (#Nil()) { refuse("a '\\' at the end") }

range = (low : Int, high : Int) -> Range { (low = low, high = high) }

single_range = (char : String) -> Array[Range] {
	code = strings.code_at(char, 0)
	arrays.of(range(code, code))
}

empty_sequence = #Sequence(arrays.of())

digit_ranges = arrays.of(range(48, 57))

word_ranges = arrays.of(range(97, 122), range(65, 90), range(48, 57), range(95, 95))

white_space_ranges = arrays.of(range(32, 32), range(9, 10))

// What '.' stands for: the letters come first, because the first is the simplest.
any_ranges = arrays.append(
	word_ranges,
	arrays.of(range(32, 47), range(58, 64), range(91, 94), range(96, 96), range(123, 126), range(233, 233), range(26085, 26085)),
)

// The codes of 'any_ranges' that are in none of the ranges.
complement = (ranges : Array[Range]) -> Array[Range] {
	remaining = arrays.fold(ranges, any_ranges, (remaining, (low, high)) {
		arrays.flat_map(remaining, (one) {
			arrays.of(range(one.low, math.min(one.high, low - 1)), range(math.max(one.low, high + 1), one.high))
			|> arrays.filter((part) { part.low <= part.high })
		})
	})
	@if(arrays.is_empty(remaining), refuse("a class that excludes every usual character"), remaining)
}
