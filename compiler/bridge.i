// SPDX-License-Identifier: GPL-3.0-or-later

// The compiler service for a compile-time call [7.1]. Make compiles this
// entry point with the same parser and syntax representation as the CLI.
// Only a syntax value crosses into the program that executes the macro.

(
	compiler/expansion/stream,
	compiler/faults,
	compiler/parser,
	(#Tree) = compiler/quotation,
	(bound) = std/core,
)

offer : ((String, Int, Int) -> #Syntax, (String) -> Array[#Syntax]) -> () = @extern("i_compiler_offer", pure = #True())
make : (String, String, Array[#Syntax]) -> #Syntax = @extern("i_compiler_syntax", pure = #True())
locate : (#Syntax, Int, Int) -> #Syntax = @extern("i_compiler_at", pure = #True())

syntax = (s : #Tree, line : Int, column : Int) -> #Syntax {
	children = arrays.map(s.children, (part) { syntax(part, line, column) })
	value = make(s.kind, s.text, children)
	s.at
	|> (#Some(at) ? at.line > 0) {
		row = @if(line == 0, 0, line + at.line - 1)
		col = at.column + @if(at.line == 1, column - 1, 0)
		locate(value, row, col)
	}
	 & (_) { value }
}

parse = (text : String, line : Int, column : Int) -> #Syntax {
	@if(strings.contains(text, "\u{0}"), panic("Invalid source text."), ())
	source = encoding.from_utf8_lossy(encoding.to_utf8(text))
	tree = catch(() { quotation.statements(parser.statements(0, source)) })
		|> (#Ok(value)) { value }
		 & (#Error(fault)) {
			message = faults.identifier(fault.rule) <> ": " <> fault.message
			error = #Tree(..quotation.tree("Error"), text = message, at = fault.at)
			quotation.list(arrays.of(error))
		 }
	syntax(tree, line, column)
}

main = () <- (files : #Files) {
	read = bound((path : String) {
		text = or_panic(() { files.read(path) })
		nodes = or_panic(() { stream.arguments(text) })
		arrays.map(nodes, (node) { syntax(node, 0, 0) })
	})
	offer(parse, read)
}
