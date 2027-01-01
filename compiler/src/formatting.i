// SPDX-License-Identifier: GPL-3.0-or-later

// A document has two views. The parser sees statement separators.
// The layout pass sees spelling, explicit separators and comments.

(
	(#Place) = compiler/core,
	(#Fault, fail) = compiler/faults,
	compiler/formatting/flow,
	compiler/formatting/indent,
	compiler/formatting/lines,
	compiler/formatting/pieces,
	compiler/formatting/render,
	compiler/formatting/spacing,
	compiler/parser,
	(#Import) = compiler/syntax,
	(#Token) = compiler/tokens,
)

(
	format,
)

#Document = (
	tokens  = Array[#Token],
	written = Array[#Token],
	imports = Array[#Import],
	exports = Bool,
)

read = (text : String) <- (_ : #Fail[#Fault]) -> #Document {
	scanned = tokens.scan(0, text)
	module = parser.parse_tokens(scanned)
	#Document(tokens = scanned, written = tokens.written(0, text), imports = module.imports, exports = not(arrays.is_empty(module.exports)))
}

// Compare statements after removing only optional separators. A newline
// that begins a new statement already appears as a semicolon here.
code = (doc : #Document) -> List[String] {
	start = @if(arrays.is_empty(doc.imports), 0, arrays.at(doc.tokens, 0).close + 1)
	trim = (before : List[String], commas : Bool) -> List[String] {
		before
		|> (#Cons(";", more)) { trim(more, commas) }
		 & (#Cons(",", more) ? commas) { trim(more, commas) }
		 & (_) { before }
	}
	next = (i : Int, before : List[String]) -> List[String] {
		token = arrays.at(doc.tokens, i)
		token.text
		|> ("") { trim(before, #False()) }
		 & (";") {
			before
			|> (#Nil()) { next(i + 1, before) }
			 & (#Cons(_ : ";" | "{", _)) { next(i + 1, before) }
			 & (_) { next(i + 1, #Cons(";", before)) }
		 }
		 & (close : ")" | "]" | "}") { next(i + 1, #Cons(close, trim(before, #True()))) }
		 & (word) { next(i + 1, #Cons(word, before)) }
	}
	next(start, #Nil())
}

imports = (doc : #Document) -> Array[(Option[String], String, Array[String])] {
	arrays.sort(arrays.map(doc.imports, (item) {
		names = arrays.sort(arrays.map(item.names, ((_, name)) { name }))
		(item.alias, item.path, names)
	}))
}

comments = (doc : #Document) -> Array[String] {
	arrays.sort(arrays.choose(doc.written, (t) { @if(t.kind == "comment", #Some(t.text), #None()) }))
}

// format parses the result of a change and checks the tokens, imports
// and comments before letting the caller replace the source file.
format = (text : String) <- (_ : #Fail[#Fault]) -> String {
	before = read(text)
	imports_present = not(arrays.is_empty(before.imports))
	(items, stop) = pieces.read(before.written)
	(body, end) = flow.arrange(items, stop, imports_present, before.exports)
	rows = indent.apply(lines.split(body, end))
	result = render.render(spacing.join(rows, imports_present))
	@if(result == text, text, {
		after = read(result)
		same = code(before) == code(after) && imports(before) == imports(after) && comments(before) == comments(after)
		@if(same, result, fail("3.4", #Place(file = 0, line = 1, column = 1), "Formatting would change the meaning of this file."))
	})
}
