// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Texts that a regular expression matches, for 'std/data/samples'. What only looks at the text around it, such as '\b' or
// '(?!x)', is left out, so the caller checks what it gets.

(
	std/collections/arrays,
	(#Cons, #Nil, List, of_array) = std/collections/lists,
	(not) = std/core,
	std/data/math,
	std/data/strings,
	(raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Random) = std/system/random,
)

(
	matching,
)

// One character, whose code is in one of the ranges.
#One = (Array[(Int, Int)])
#Each = (Array[Part])
#Either = (Array[Part])
#Many = (Part, least = Int, most = Option[Int])
#Start = ()
#End = ()

Part = #One | #Each | #Either | #Many | #Start | #End

Parsed = (Part, List[String])

// A text that the pattern matches. 'around' makes what is before and after the match, where the pattern allows it, and
// 'more' decides whether a part that can occur any number of times occurs once more. A failure says what the pattern
// has that nothing is made for.
matching = (pattern : String, around : () <- (#Random) -> String, more : () <- (#Random) -> Bool) <- (_ : #Random, _ : #Fail[String]) -> String {
	(whole, rest) = either(of_array(strings.chars(pattern)))
	rest |> (#Nil()) { () } & (_) { raise("a ')' without a '('") }
	parts = whole
		|> (#Either(cases)) { random.pick(cases) } & (other) { other }
		|> (#Each(parts)) { parts }
		 & (other) { arrays.of(other) }
	before = arrays.first(parts) |> (#Some(#Start())) { "" } & (_) { around() }
	after = arrays.last(parts) |> (#Some(#End())) { "" } & (_) { around() }
	before <> written(#Each(parts), more) <> after
}

written = (part : Part, more : () <- (#Random) -> Bool) <- (_ : #Random) -> String {
	part
	|> (#One(ranges)) {
		(low, high) = random.pick(ranges)
		strings.from_codes(arrays.of(random.int(low, high + 1)))
	}
	 & (#Each(parts)) { arrays.map(parts, (one : Part) { written(one, more) }) |> strings.join("") }
	 & (#Either(cases)) { written(random.pick(cases), more) }
	 & (#Many(inner, least = least, most = most)) { repeated(inner, least, most, more, 0, "") }
	 & (_) { "" }
}

repeated = (
	part  : Part,
	least : Int,
	most  : Option[Int],
	more  : () <- (#Random) -> Bool,
	count : Int,
	text  : String,
) <- (_ : #Random) -> String {
	full = most |> (#Some(bound)) { count >= bound } & (#None()) { #False() }
	count < least || { not(full) && more() }
	|> (#True()) { repeated(part, least, most, more, count + 1, text <> written(part, more)) }
	 & (#False()) { text }
}

// ---- The parser ----

either = (input : List[String]) -> Parsed {
	(first, rest) = each(input, arrays.of())
	rest
	|> (#Cons("|", others)) {
		(second, end) = either(others)
		cases = second |> (#Either(cases)) { cases } & (other) { arrays.of(other) }
		(#Either(arrays.append(arrays.of(first), cases)), end)
	}
	 & (_) { (first, rest) }
}

each = (input : List[String], parts : Array[Part]) -> Parsed {
	input
	|> (#Cons(c, rest) ? c != "|" && c != ")") {
		(atom, after) = one(c, rest)
		(part, end) = counted(atom, after)
		each(end, arrays.append(parts, arrays.of(part)))
	}
	 & (_) { (#Each(parts), input) }
}

nothing = #Each(arrays.of())

one : (String, List[String]) <- (#Fail[String]) -> Parsed =
	  ("(", #Cons("?", rest)) { special(rest) }
	& ("(", rest) { group(rest) }
	& (".", rest) { (#One(plain), rest) }
	& ("^", rest) { (#Start(), rest) }
	& ("$", rest) { (#End(), rest) }
	& ("[", #Cons("^", rest)) {
		(ranges, end) = class(rest, arrays.of())
		(#One(without(ranges)), end)
	}
	& ("[", rest) {
		(ranges, end) = class(rest, arrays.of())
		(#One(ranges), end)
	}
	& ("\\", #Cons(c, rest) ? strings.contains("bBAzZG", c)) { (nothing, rest) }
	& ("\\", rest) {
		(ranges, end) = escaped(rest)
		(#One(ranges), end)
	}
	& (c, rest) { (#One(only(c)), rest) }

group = (input : List[String]) -> Parsed {
	(part, rest) = either(input)
	rest |> (#Cons(")", end)) { (part, end) } & (_) { raise("a '(' without a ')'") }
}

// What follows '(?'.
special = (input : List[String]) -> Parsed {
	input
	|> (#Cons(":", rest)) { group(rest) }
	 & (#Cons("=", rest)) { (nothing, group(rest).1) }
	 & (#Cons("!", rest)) { (nothing, group(rest).1) }
	 & (#Cons("<", #Cons("=", rest))) { (nothing, group(rest).1) }
	 & (#Cons("<", #Cons("!", rest))) { (nothing, group(rest).1) }
	 & (#Cons("<", rest)) { group(after(rest, ">")) }
	 & (#Cons("'", rest)) { group(after(rest, "'")) }
	 & (#Cons(c, rest) ? strings.contains("imnsx-", c)) { special(rest) }
	 & (#Cons(")", rest)) { (nothing, rest) }
	 & (_) { raise("a group of an unknown kind") }
}

// What is left after the next 'end'.
after = (input : List[String], end : String) -> List[String] {
	input |> (#Cons(c, rest)) { c == end |> (#True()) { rest } & (#False()) { after(rest, end) } } & (#Nil()) { raise("no " <> end) }
}

// How often the part before it occurs. A '?' after that changes only which match is found first.
counted = (part : Part, input : List[String]) -> Parsed {
	many = (least : Int, most : Option[Int], rest : List[String]) {
		(#Many(part, least = least, most = most), rest |> (#Cons("?", end)) { end } & (_) { rest })
	}
	input
	|> (#Cons("*", rest)) { many(0, #None(), rest) }
	 & (#Cons("+", rest)) { many(1, #None(), rest) }
	 & (#Cons("?", rest)) { many(0, #Some(1), rest) }
	 & (#Cons("{", rest)) {
		number(rest, "")
		|> ((#Some(least), #Cons("}", end))) { many(least, #Some(least), end) }
		 & ((#Some(least), #Cons(",", more))) {
			number(more, "") |> ((most, #Cons("}", end))) { many(least, most, end) } & (_) { (part, input) }
		 }
		 & (_) { (part, input) }
	 }
	 & (_) { (part, input) }
}

number = (input : List[String], digits : String) -> (Option[Int], List[String]) {
	input
	|> (#Cons(c, rest) ? strings.is_digit(c)) { number(rest, digits <> c) }
	 & (_) { (strings.parse_int(digits), input) }
}

// What follows '['. A ']' that comes first is a character of the class.
class = (input : List[String], ranges : Array[(Int, Int)]) -> (Array[(Int, Int)], List[String]) {
	input
	|> (#Nil()) { raise("a '[' without a ']'") }
	 & (#Cons("]", rest) ? not(arrays.is_empty(ranges))) { (ranges, rest) }
	 & (#Cons(c, rest)) {
		(low, next) = c == "\\" |> (#True()) { escaped(rest) } & (#False()) { (only(c), rest) }
		next
		|> (#Cons("-", #Cons(end, others)) ? end != "]" && arrays.length(low) == 1) {
			(high, left) = end == "\\" |> (#True()) { escaped(others) } & (#False()) { (only(end), others) }
			class(left, arrays.append(ranges, arrays.of((arrays.at(low, 0).0, arrays.at(high, 0).1))))
		}
		 & (_) { class(next, arrays.append(ranges, low)) }
	 }
}

// What follows '\'.
escaped = (input : List[String]) -> (Array[(Int, Int)], List[String]) {
	input
	|> (#Cons("d", rest)) { (digits, rest) }
	 & (#Cons("w", rest)) { (word, rest) }
	 & (#Cons("s", rest)) { (blank, rest) }
	 & (#Cons("D", rest)) { (without(digits), rest) }
	 & (#Cons("W", rest)) { (without(word), rest) }
	 & (#Cons("S", rest)) { (without(blank), rest) }
	 & (#Cons("t", rest)) { (only("\t"), rest) }
	 & (#Cons("n", rest)) { (only("\n"), rest) }
	 & (#Cons("r", rest)) { (only("\r"), rest) }
	 & (#Cons(c, _) ? strings.is_letter(c) || strings.is_digit(c)) { raise("'\\" <> c <> "'") }
	 & (#Cons(c, rest)) { (only(c), rest) }
	 & (#Nil()) { raise("a '\\' at the end") }
}

only = (c : String) -> Array[(Int, Int)] {
	code = strings.code_at(c, 0)
	arrays.of((code, code))
}

digits = arrays.of((48, 57))

word = arrays.of((97, 122), (65, 90), (48, 57), (95, 95))

blank = arrays.of((32, 32), (9, 10))

// What '.' stands for: the letters come first, because the first is the simplest.
plain = arrays.append(word, arrays.of((32, 47), (58, 64), (91, 94), (96, 96), (123, 126), (233, 233), (26085, 26085)))

// The parts of 'plain' that are in none of the ranges.
without = (ranges : Array[(Int, Int)]) -> Array[(Int, Int)] {
	left = arrays.fold(ranges, plain, (left : Array[(Int, Int)], (low, high)) {
		arrays.flat_map(left, ((from, to)) {
			arrays.of((from, math.min(to, low - 1)), (math.max(from, high + 1), to)) |> arrays.filter(((from, to)) { from <= to })
		})
	})
	arrays.is_empty(left) |> (#True()) { raise("a class that excludes every usual character") } & (#False()) { left }
}
