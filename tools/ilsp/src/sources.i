// SPDX-License-Identifier: GPL-3.0-or-later

// The compiler and editor both count UTF-16 code units from one.
// Only the protocol converts these positions to zero-based coordinates.

(
	(#Place) = compiler/core,
	(#Module) = compiler/modules,
	(#Node) = compiler/syntax,
	(#Token) = compiler/tokens,
	compiler/typing,
)

(
	#File(..),
	#Use(..),
	Kind,
	#Index(..),
	#Span(..),
	open,
	line,
	end,
	move,
	span,
	compare,
	contains,
	lookup,
	definition,
)

// A #File contains the source used for analysis, including a final empty line.
#File = (module = #Module, lines = Array[String], tokens = Array[#Token])

// A #Span includes its first position and excludes its last.
#Span = (start = #Place, end = #Place)

// Kind names the categories advertised by semantic token support.
Kind = "namespace" | "type" | "function" | "variable" | "parameter" | "property"

// A #Use records a name as written. A hole represents an unknown declaration
// or an occurrence with no expression, such as an import.
#Use = (at = #Place, name = String, kind = Kind, declaration = Bool, target = #Node, expression = #Node)

// An #Index holds the occurrences of a file in source order.
#Index = (uses = Array[#Use], calls = Array[#Node], owners = #Map[Int, #Place], aliases = #Map[String, #Node])

// open scans a document without requiring all brackets to be closed.
open = (m : #Module) -> #File {
	lines = arrays.map(strings.split(m.text, "\n"), (s) {
		@if(strings.ends_with(s, "\r"), strings.take(s, strings.length(s) - 1), s)
	})
	scanned = catch(() { tokens.partial(m.id, m.text) }) |> (#Ok(found)) { found } & (#Error(_)) { arrays.of() }
	#File(module = m, lines = lines, tokens = scanned)
}

// line returns an empty string outside the file.
line = (f : #File, n : Int) -> String { options.default_value(arrays.get(f.lines, n - 1), "") }

// end is the first position after the document.
end = (f : #File) -> #Place {
	last = arrays.length(f.lines)
	#Place(file = f.module.id, line = last, column = strings.length(line(f, last)) + 1)
}

// move shifts a position on its line.
move = (p : #Place, delta : Int) -> #Place { #Place(..p, column = p.column + delta) }

// span selects a token or a prefix on one line.
span = (at : #Place, length : Int) -> #Span { #Span(start = at, end = move(at, length)) }

// compare orders positions in the same file.
compare = (a : #Place, b : #Place) -> Int { @if(a.line == b.line, a.column - b.column, a.line - b.line) }

// contains includes the cursor just after a word.
contains = (s : #Span, p : #Place) -> Bool { compare(s.start, p) <= 0 && compare(p, s.end) <= 0 }

// lookup prefers the start of a name when two spans touch.
lookup = (index : #Index, p : #Place) -> Option[#Use] {
	search = (first : Int, last : Int) -> Option[#Use] {
		@if(first == last, {
			arrays.get(index.uses, first - 1) |> options.filter((u) { contains(span(u.at, strings.length(u.name)), p) })
		}, {
			mid = first + { last - first } / 2
			@if(compare(arrays.at(index.uses, mid).at, p) > 0, search(first, mid), search(mid + 1, last))
		})
	}
	search(0, arrays.length(index.uses))
}

// definition uses the label of a field even if its value starts on another line.
definition = (u : #Use) -> #Span {
	t = u.target
	at = @if(typing.known(t), t.token.at, u.at)
	start = @if(u.kind == "property", options.default_value(t.spelling.key, at), at)
	span(start, strings.length(u.name))
}
