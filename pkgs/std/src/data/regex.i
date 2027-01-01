// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Regular expressions on the UTF-16 code units of a string. A pattern from outside the program goes through 'check'
// first. A mistake in a pattern that the program writes stops the program.

(
	std/collections/arrays,
	(if, not) = std/core,
	std/data/math,
	std/data/strings,
	(raise) = std/failures,
	(#None, #Some, Option) = std/options,
)

(
	#Match(..),
	#InvalidPattern(..),
	is_match,
	find,
	replace,
	replace_with,
	split,
	escape,
	check,
	find_all,
)

// A #Match holds the matched text, its starting index, and one string per capturing group.
#Match = (text = String, index = Int, groups = Array[String])

// An #InvalidPattern says what is wrong with a pattern.
#InvalidPattern = (message = String)

// check returns a valid pattern or raises '#InvalidPattern' for an error or a backreference.
check = (pattern : String) <- (_ : #Fail[#InvalidPattern]) -> String {
	problem(pattern) |> ("") { pattern } & (message) { raise(#InvalidPattern(message = message)) }
}

// is_match reports whether the pattern matches anywhere in the text.
is_match = (text : String, pattern : String) -> Bool { not(arrays.is_empty(found(text, pattern, 1))) }

// find returns the first match of the pattern, or '#None' if there is none.
find = (text : String, pattern : String) -> Option[#Match] { arrays.first(find_all(text, pattern, 1)) }

// find_all returns up to 'matches' nonoverlapping matches from left to right.
find_all = (text : String, pattern : String, matches : Int = math.max_int) -> Array[#Match] {
	arrays.map(found(text, pattern, matches), ((part, index, groups)) {
		#Match(text = part, index = index, groups = groups)
	})
}

// split returns the parts between matches. Captured groups do not add parts.
split = (text : String, pattern : String) -> Array[String] { between(text, find_all(text, pattern), (_) { "" }) }

// replace_with replaces each match by what 'change' returns for it.
replace_with = [N](text : String, pattern : String, change : (#Match) <- (..N) -> String) -> String {
	strings.join(between(text, find_all(text, pattern), change), "")
}

between = [N](text : String, found : Array[#Match], change : (#Match) <- (..N) -> String) -> Array[String] {
	after = (match : #Match) { match.index + strings.length(match.text) }
	arrays.init(arrays.length(found) + 1, (index) {
		start = @if(index == 0, 0, after(arrays.at(found, index - 1)))
		arrays.get(found, index)
		|> (#None()) { strings.skip(text, start) }
		 & (#Some(match)) { strings.slice(text, start, match.index - start) <> change(match) }
	})
}

problem : (String) -> String = @extern("i_p_regex_problem", pure = #True())
found : (String, String, Int) -> Array[(String, Int, Array[String])] = @extern("i_p_regex_matches", pure = #True())

// replace replaces matches in the text. '$1' in the replacement stands for the first group.
replace : (text : String, pattern : String, replacement : String) -> String =
	@extern("i_p_regex_replace", pure = #True())

// escape quotes metacharacters so the pattern matches the text literally.
escape : (text : String) -> String = @extern("i_p_regex_escape", pure = #True())
