// SPDX-License-Identifier: GPL-3.0-or-later

// A language for texts with values in them. '--- template greeting(name : String)' defines a function with these parameters,
// which returns the text of the region. What stands between '{{' and '}}' is an expression of i, whose value is a String.

(
	template,
)

template = (header : String, text : String) <- (compiler : #Compiler) -> #Syntax {
	// Line 0 is the rest of the divider.
	strings.index_of(header, "(")
	|> (#None()) { compiler.at(syntax.error("A template has parameters, as in 'page(title : String)'."), 0, 1) }
	 & (#Some(opening)) {
		name = compiler.at(syntax.var(strings.trim(strings.take(header, opening))), 0, 1)
		// 'body' stands for what the text says.
		function = syntax.expression(strings.skip(header, opening) <> " -> String { body }", 0, opening + 1)
		syntax.definitions(arrays.of((name, syntax.replace(function, "body", joined(text, 1, 1)))))
	 }
}

// The syntax of a text that starts at a line and a column of the region.
joined = (text : String, line : Int, column : Int) <- (compiler : #Compiler) -> #Syntax {
	strings.index_of(text, "{{")
	|> (#None()) { syntax.text(text) }
	 & (#Some(opening)) {
		before = strings.take(text, opening)
		(at_line, at_column) = after(before, line, column)
		rest = strings.skip(text, opening + 2)
		strings.index_of(rest, "}}")
		|> (#None()) { compiler.at(syntax.error("'{{' has no '}}'."), at_line, at_column) }
		 & (#Some(closing)) {
			value = syntax.expression(strings.take(rest, closing), at_line, at_column + 2)
			(next_line, next_column) = after(strings.take(text, opening + closing + 4), line, column)
			others = joined(strings.skip(rest, closing + 2), next_line, next_column)
			before_syntax = syntax.text(before)
			`{ ~before_syntax <> ~value <> ~others }
		 }
	 }
}

// The place where a text ends that starts at a place.
after = (text : String, line : Int, column : Int) -> (Int, Int) {
	lines = strings.split(text, "\n")
	last = strings.length(arrays.at(lines, arrays.length(lines) - 1))
	arrays.length(lines) == 1
	|> (#True()) { (line, column + last) }
	 & (#False()) { (line + arrays.length(lines) - 1, last + 1) }
}
