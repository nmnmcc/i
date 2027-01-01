// SPDX-License-Identifier: GPL-3.0-or-later

// Templates use '{{' and '}}' to enclose i expressions of type String.

(
	template,
)

// template defines the function in 'header', such as 'page(title : String)'. It returns the lines with the
// expressions replaced by their values.
template = (header : String, ..lines : String) <- (compiler : #Compiler) -> #Syntax {
	text = strings.join(arrays.of(..lines), "\n")
	strings.index_of(header, "(")
	|> (#None()) {
		error = syntax.error("A template has parameters, as in 'page(title : String)'.")
		compiler.at(error, line = 1, column = 1)
	}
	 & (#Some(opening)) {
		name = compiler.at(syntax.var(strings.trim(strings.take(header, opening))), line = 1, column = 1)
		// 'body' stands for what the text says.
		signature = strings.skip(header, opening) <> " -> String { body }"
		function = syntax.expression(signature, line = 1, column = opening + 1)
		body = concatenation(text, line = 2, column = 1)
		syntax.definitions(arrays.of((name, syntax.replace(function, "body", body))))
	 }
}

// concatenation returns the syntax that joins the parts of a text that starts at a position in the macro arguments.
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
