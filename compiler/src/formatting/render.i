// SPDX-License-Identifier: GPL-3.0-or-later

// Align adjacent comments and leave a single blank line where the
// author separated groups. Do not put blank lines against brackets.

(
	(#Line) = compiler/formatting/lines,
	(closes) = compiler/formatting/pieces,
	(runs) = compiler/formatting/separators,
	(width) = compiler/formatting/spacing,
)

(
	render,
)

// A comment on its own line follows the next item. A comment before
// a closing bracket is still inside that bracket.
standalone = (lines : Array[#Line]) -> Array[#Line] {
	next = (i : Int, indent : Int, pad : Int, result : List[#Line]) -> Array[#Line] {
		@if(i < 0, lists.to_array(result), {
			line = arrays.at(lines, i)
			arrays.first(line.items)
			|> (#None()) {
				note = #Line(..line, indent = indent, pad = pad, text = line.comment)
				next(i - 1, indent, pad, #Cons(note, result))
			}
			 & (#Some(p) ? closes(p)) { next(i - 1, line.indent + 1, 0, #Cons(line, result)) }
			 & (#Some(_)) { next(i - 1, line.indent, line.pad, #Cons(line, result)) }
		})
	}
	next(arrays.length(lines) - 1, 0, 0, #Nil())
}

trailing = (lines : Array[#Line]) -> Array[#Line] {
	align = (line : #Line) { line.comment != "" && not(arrays.is_empty(line.items)) }
	groups = runs(lines, (i, row) {
		previous = arrays.at(lines, i - 1)
		not(align(row) && align(previous)) || row.indent != previous.indent
	})
	arrays.flat_map(groups, (group) {
		@if(not(align(arrays.at(group, 0))), group, {
			lengths = arrays.map(group, (line) { line.pad + width(line.text) })
			column = options.or_panic(arrays.max(lengths)) + 1
			arrays.map_indexed(group, (i, line) {
				spaces = strings.repeat(" ", column - arrays.at(lengths, i))
				#Line(..line, text = line.text <> spaces <> line.comment)
			})
		})
	})
}

// render writes tabs for indentation and spaces for alignment.
render = (lines : Array[#Line]) -> String {
	rows = trailing(standalone(lines))
	text = coroutines.collect((emit : (String) -> ()) {
		next = (i : Int, blank : Bool, opened : Bool) -> () {
			arrays.get(rows, i)
			|> (#None()) { () }
			 & (#Some(line) ? line.text == "") { next(i + 1, #True(), opened) }
			 & (#Some(line)) {
				close = arrays.first(line.items) |> (#Some(p)) { closes(p) } & (_) { #False() }
				open = arrays.last(line.items) |> (#Some(p)) { options.is_some(p.close) } & (_) { #False() }
				@if(blank && not(opened || close), emit("\n"), ())
				emit(strings.repeat("\t", line.indent) <> strings.repeat(" ", line.pad) <> line.text <> "\n")
				next(i + 1, #False(), open)
			 }
		}
		next(0, #False(), #True())
	})
	strings.concat(text)
}
