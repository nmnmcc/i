// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Text. A String is a sequence of UTF-16 code units, and indexes count those units. A single character
// is a String of one unit, or its code as an Int. Comparisons are by code unit, without regard to a culture.
//
//     names = strings.split("ada, alan", ", ") // arrays.of("ada", "alan")
//     number = strings.pad_start("7", 3, "0")  // "007"

(
	std/collections/arrays,
	(if, show) = std/core,
	(#None, #Some, Option) = std/options,
)

(
	length,
	at,
	code_at,
	codes,
	from_codes,
	chars,
	slice,
	skip,
	split,
	lines,
	words,
	join,
	concat,
	contains,
	starts_with,
	ends_with,
	index_of,
	last_index_of,
	replace,
	trim,
	trim_start,
	trim_end,
	to_upper,
	to_lower,
	pad_start,
	pad_end,
	repeat,
	reverse,
	parse_int,
	parse_float,
	format,
	is_digit,
	is_letter,
	is_whitespace,
	is_empty,
	get,
	take,
)

// length returns the number of code units.
length : (text : String) -> Int = @extern("i_n_string_length", pure = #True(), plain = #True())

// code_at returns the code of the character at 'index'. An index outside the string stops the program.
code_at : (text : String, index : Int) -> Int = @extern("i_n_string_code", pure = #True(), plain = #True())

// slice returns up to 'count' characters from the index 'start'. Parts outside the string are left out.
slice : (text : String, start : Int, count : Int) -> String = @extern("i_p_string_slice", pure = #True())

// from_codes returns the string of the characters with these codes. A code outside 0 to 65535 stops the program.
from_codes : (codes : Array[Int]) -> String = @extern("i_p_string_of_codes", pure = #True())

// join returns the parts with 'separator' between each two.
join : (parts : Array[String], separator : String) -> String = @extern("i_p_string_join", pure = #True())

// at returns the character at 'index', counting from 0. An index outside the string stops the program.
at : (text : String, index : Int) -> String = @extern("i_p_string_at", pure = #True())

// split returns the parts between the occurrences of 'separator'. An empty separator stops the program.
split : (text : String, separator : String) -> Array[String] = @extern("i_p_split", pure = #True())

// lines returns the lines without their line breaks. A line break at the end starts no further line.
lines : (text : String) -> Array[String] = @extern("i_p_lines", pure = #True())

// words returns the parts between runs of white space.
words : (text : String) -> Array[String] = @extern("i_p_words", pure = #True())
find : (String, String, Bool) -> Int = @extern("i_p_string_find", pure = #True())
trim_ends : (String, Bool, Bool) -> String = @extern("i_p_trim", pure = #True())
change_case : (String, Bool) -> String = @extern("i_p_case_text", pure = #True())

// reverse returns the characters in the opposite order. A pair of surrogates stays together.
reverse : (String) -> String = @extern("i_p_reverse_text", pure = #True())
number : [A](String, Bool) -> Array[A] = @extern("i_p_parse_number", pure = #True())

// format returns the number with 'places' places after the point, of which there are at most 99.
format : (Float, Int) -> String = @extern("i_p_format", pure = #True())

// is_letter reports whether the string is one letter.
is_letter : (String) -> Bool = @extern("i_p_letter", pure = #True())

// is_whitespace reports whether the string is one white-space character.
is_whitespace : (String) -> Bool = @extern("i_p_whitespace", pure = #True())

// repeat returns the text 'count' times in a row. It stops the program if 'count' is negative or the result is too
// long.
repeat : (text : String, count : Int) -> String = @extern("i_p_repeat_text", pure = #True())

// codes returns the codes of the characters.
codes = (text : String) -> Array[Int] { arrays.init(length(text), (i) { code_at(text, i) }) }

// chars returns the characters, each as a string.
chars = (text : String) -> Array[String] { arrays.init(length(text), (i) { at(text, i) }) }

// skip returns the characters after the first 'count'.
skip = (text : String, count : Int) -> String { @if(count <= 0, text, slice(text, count, length(text))) }

// take returns the first 'count' characters, or all of them if there are fewer.
take = (text : String, count : Int) -> String { slice(text, 0, count) }

// get returns the character at 'index', or '#None' if the string has none there.
get = (text : String, index : Int) -> Option[String] {
	@if(index >= 0 && index < length(text), #Some(at(text, index)), #None())
}

// is_empty reports whether the text has no characters.
is_empty = (text : String) -> Bool { length(text) == 0 }

// concat returns the parts, one after the other.
concat = (parts : Array[String]) -> String { join(parts, "") }

// starts_with reports whether the text begins with 'part'.
starts_with = (text : String, part : String) -> Bool { take(text, length(part)) == part }

// ends_with reports whether the text ends with 'part'.
ends_with = (text : String, part : String) -> Bool { skip(text, length(text) - length(part)) == part }

// contains reports whether 'part' occurs in the text.
contains = (text : String, part : String) -> Bool { find(text, part, #False()) >= 0 }

found = (-1) { #None() } & (index : Int) { #Some(index) }

// index_of returns where 'part' first occurs, or '#None' if it does not.
index_of = (text : String, part : String) -> Option[Int] { found(find(text, part, #False())) }

// last_index_of returns where 'part' last occurs, or '#None' if it does not.
last_index_of = (text : String, part : String) -> Option[Int] { found(find(text, part, #True())) }

// replace returns the text with every occurrence of 'part' replaced with 'other'. An empty 'part' stops the program.
replace = (text : String, part : String, other : String) -> String {
	@if(part == "", panic("strings.replace: the part to replace is empty."), join(split(text, part), other))
}

// trim returns the text without the white space at either end.
trim = (text : String) -> String { trim_ends(text, #True(), #True()) }

// trim_start returns the text without the white space at its start.
trim_start = (text : String) -> String { trim_ends(text, #True(), #False()) }

// trim_end returns the text without the white space at its end.
trim_end = (text : String) -> String { trim_ends(text, #False(), #True()) }

// to_upper returns the text in upper case, without regard to a culture.
to_upper = (text : String) -> String { change_case(text, #True()) }

// to_lower returns the text in lower case, without regard to a culture.
to_lower = (text : String) -> String { change_case(text, #False()) }

// is_digit reports whether the string is one of the digits '0' to '9'.
is_digit = (text : String) -> Bool { length(text) == 1 && code_at(text, 0) >= 48 && code_at(text, 0) <= 57 }

// parse_int returns the integer that the whole string writes, with an optional sign, or '#None' if it writes none.
parse_int = (text : String) -> Option[Int] { arrays.first(number[Int](text, #False())) }

// parse_float returns the number that the whole string writes, with an optional sign, fraction, and exponent, or
// '#None' if it writes none. 'NaN', 'Infinity', and a number outside the range of 'Float' are none.
parse_float = (text : String) -> Option[Float] { arrays.first(number[Float](text, #True())) }

padding = (name : String, text : String, width : Int, filler : String) -> String {
	@if(length(filler) != 1, panic(name <> ": the filler must be one character."), ())
	@if(width < 0, panic(name <> ": a string cannot have " <> show(width) <> " characters."), ())
	@if(length(text) >= width, "", repeat(filler, width - length(text)))
}

// pad_start returns the text filled with 'filler', a string of one character, on the left up to 'width' characters. It
// stops the program if 'filler' is not one character or 'width' is negative.
pad_start = (text : String, width : Int, filler : String) -> String {
	padding("strings.pad_start", text, width, filler) <> text
}

// pad_end returns the text filled with 'filler', a string of one character, on the right up to 'width' characters. It
// stops the program if 'filler' is not one character or 'width' is negative.
pad_end = (text : String, width : Int, filler : String) -> String {
	text <> padding("strings.pad_end", text, width, filler)
}
