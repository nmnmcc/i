// SPDX-License-Identifier: GPL-3.0-or-later

// After choosing the breaks, the text has a fixed number of lines.
// Indentation and alignment can refer to those numbers.

(
	(#Piece, broken) = compiler/formatting/pieces,
	(runs) = compiler/formatting/separators,
)

(
	Position,
	#Line(..),
	split,
)

// A Position identifies the start of a branch on a preceding line.
Position = (line = Int, index = Int, indent = Int)

// A #Line has code, a comment, both or neither. 'closes' identifies
// the line with the opening bracket. 'align' identifies a branch.
#Line = (
	items   = Array[#Piece],
	comment = String,
	indent  = Int,
	pad     = Int,
	closes  = Int,
	align   = Option[Position],
	named   = Bool,
	text    = String,
)

line = (items : Array[#Piece], comment : String) -> #Line {
	#Line(items = items, comment = comment, indent = 0, pad = 0, closes = -1, align = #None(), named = #False(), text = "")
}

flatten = (group : Array[#Piece], emit : (#Piece) -> ()) -> () {
	arrays.each_indexed(group, (i, p) {
		p.close
		|> (#None()) { emit(p) }
		 & (#Some(close)) {
			branch = p.text == "(" && {
				arrays.get(group, i + 1)
				|> (#Some(next)) { next.text == "{" || next.text == "->" || next.text == "<-" }
				 & (#None()) { #False() }
			}
			emit(#Piece(..p, body = arrays.of(), branch = branch))
			flatten(p.body, emit)
			emit(close)
		 }
	})
}

// split makes an individual line for each comment above an item.
split = (body : Array[#Piece], end : #Piece) -> Array[#Line] {
	tokens = coroutines.collect((emit : (#Piece) -> ()) {
		flatten(body, emit)
		emit(end)
	})
	groups = runs(tokens, (i, p) { p.kind == "end" || broken(p) || arrays.at(tokens, i - 1).after != "" })
	coroutines.collect((emit : (#Line) -> ()) {
		blank = line(arrays.of(), "")
		arrays.each(groups, (items) {
			first = arrays.at(items, 0)
			arrays.each(first.above, (note) {
				@if(note.blank, emit(blank), ())
				emit(line(arrays.of(), note.text))
			})
			@if(first.blank, emit(blank), ())
			@if(first.kind == "end", (), emit(line(items, options.or_panic(arrays.last(items)).after)))
		})
	})
}
