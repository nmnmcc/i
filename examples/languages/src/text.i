// SPDX-License-Identifier: GPL-3.0-or-later

// A language for texts with values in them. '--- template greeting(name : String)' defines a function with these
// parameters, which returns the text of the region. What stands between '{{' and '}}' is an expression of i, whose
// value is a String.

(
	template,
)

// template is the language of the region: it defines the function that 'header' declares, such as 'page(title :
// String)', which returns 'text' with the values of its expressions. A header without parameters, or a '{{' without
// '}}', is an error at its place.
template = (header : String, text : String) <- (compiler : #Compiler) -> #Syntax {
	// Line 0 is the rest of the divider.
	strings.index_of(header, "(")
	|> (#None()) {
		error = syntax.error("A template has parameters, as in 'page(title : String)'.")
		compiler.at(error, line = 0, column = 1)
	}
	 & (#Some(opening)) {
		name = compiler.at(syntax.var(strings.trim(strings.take(header, opening))), line = 0, column = 1)
		// 'body' stands for what the text says.
		signature = strings.skip(header, opening) <> " -> String { body }"
		function = syntax.expression(signature, line = 0, column = opening + 1)
		body = concatenation(text, line = 1, column = 1)
		syntax.definitions(arrays.of((name, syntax.replace(function, "body", body))))
	 }
}

// concatenation returns the syntax that joins the parts of a text that starts at a line and a column of the region.
concatenation = (text : String, line : Int, column : Int) <- (compiler : #Compiler) -> #Syntax {
	strings.index_of(text, "{{")
	|> (#None()) { syntax.text(text) }
	 & (#Some(opening)) {
		before = strings.take(text, opening)
		(line = at_line, column = at_column) = end_of(before, line, column)
		rest = strings.skip(text, opening + 2)
		strings.index_of(rest, "}}")
		|> (#None()) { compiler.at(syntax.error("'{{' has no '}}'."), at_line, at_column) }
		 & (#Some(closing)) {
			value = syntax.expression(strings.take(rest, closing), at_line, at_column + 2)
			(line = next_line, column = next_column) = end_of(strings.take(text, opening + closing + 4), line, column)
			others = concatenation(strings.skip(rest, closing + 2), next_line, next_column)
			before_syntax = syntax.text(before)
			`{ ~before_syntax <> ~value <> ~others }
		 }
	 }
}

// end_of returns the line and the column where a text ends that starts at a line and a column.
end_of = (text : String, line : Int, column : Int) -> (line = Int, column = Int) {
	lines = strings.split(text, "\n")
	last = strings.length(arrays.at(lines, arrays.length(lines) - 1))
	@if(
		arrays.length(lines) == 1,
		(line = line, column = column + last),
		(line = line + arrays.length(lines) - 1, column = last + 1),
	)
}
