// SPDX-License-Identifier: GPL-3.0-or-later

// Recover at a definition that starts at the left margin. Keep every line number
// and the original source so that a diagnostic can still show what the user wrote.

(
	(#Place) = compiler/core,
	(#Faults) = compiler/faults,
	(code) = compiler/literals,
	compiler/parser,
	(#SourceFile, node) = compiler/syntax,
	(#Token) = compiler/tokens,
)

(
	parse,
	empty,
)

definition = (line : String) -> Bool {
	c = code(line, 0)
	{ c >= 97 && c <= 122 } || { c >= 65 && c <= 90 } || c == 95 || c == 35 || c == 64 || c == 40
}

// Drop the text of the damaged definition. Its line breaks still separate statements.
omit = (source : String, line : Int) -> Option[String] {
	lines = strings.split(source, "\n")
	start = (i : Int) -> Int { @if(i == 0 || definition(arrays.at(lines, i)), i, start(i - 1)) }
	after = (i : Int) -> Int { @if(i >= arrays.length(lines) || definition(arrays.at(lines, i)), i, after(i + 1)) }
	first = start(line - 1)
	last = after(line)
	changed = arrays.map_indexed(lines, (i, text) { @if(i < first || i >= last, text, "") })
	rest = strings.join(changed, "\n")
	@if(rest == source, #None(), #Some(rest))
}

// empty makes a placeholder at a failed definition.
empty = (at : #Place) -> #SourceFile {
	t = #Token(kind = "end", text = "", at = at, close = 0)
	#SourceFile(imports = arrays.of(), exports = arrays.of(), body = node("block", t))
}

// parse returns the surviving definitions and whether the parser had to skip any text.
parse = (id : Int, source : String) <- (_ : #Faults) -> (#SourceFile, Bool) {
	attempt = (text : String, count : Int) -> (#SourceFile, Bool) {
		catch(() { parser.parse(id, text) })
		|> (#Ok(tree)) { (tree, count != 0) }
		 & (#Error(fault)) {
			faults.add(fault)
			at = options.or_panic(fault.at)
			rest = @if(count < 16 && strings.starts_with(fault.rule, "3."), omit(text, at.line), #None())
			rest
			|> (#Some(remaining)) { attempt(remaining, count + 1) }
			 & (#None()) { (empty(at), #True()) }
		 }
	}
	attempt(source, 0)
}
