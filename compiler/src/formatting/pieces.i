// SPDX-License-Identifier: GPL-3.0-or-later

// Group a matched pair and its contents into one item. Comments move
// with the code they describe, including when imports change places.

(
	(#Token, Kind) = compiler/tokens,
)

(
	Note,
	#Piece(..),
	read,
	comma,
	last,
	after,
	apart,
	separate,
	broken,
	closes,
	value,
	separates,
)

// A Note is a comment on its own line, with any blank line above it.
Note = (text = String, blank = Bool)

// A #Piece is a token or a group. Only a group has a closing token.
// 'many' records a line break inside a group. When laying out lines,
// 'branch' identifies the opening parenthesis of a function branch.
#Piece = (
	text   = String,
	kind   = Kind,
	starts = Bool,
	blank  = Bool,
	above  = Array[Note],
	after  = String,
	body   = Array[#Piece],
	close  = Option[#Piece],
	many   = Bool,
	branch = Bool,
)

token = (text : String, kind : Kind, starts : Bool, blank : Bool, above : Array[Note], after : String) -> #Piece {
	#Piece(
		text   = text,
		kind   = kind,
		starts = starts,
		blank  = blank,
		above  = above,
		after  = after,
		body   = arrays.of(),
		close  = #None(),
		many   = #False(),
		branch = #False(),
	)
}

// read keeps the end token. It owns any comments at the end of a file.
read = (items : Array[#Token]) -> (Array[#Piece], #Piece) {
	inside = (begin : Int, end : Int) -> (Array[#Piece], #Piece, Int) {
		next = (index : Int, above : List[Note], before : List[#Piece]) -> (Array[#Piece], #Piece, Int) {
			t = arrays.at(items, index)
			previous = @if(index == 0, 0, arrays.at(items, index - 1).at.line)
			starts = t.at.line != previous
			blank = t.at.line > previous + 1
			@if(t.kind == "comment", {
				next(index + 1, #Cons((text = t.text, blank = blank), above), before)
			}, {
				trailing = arrays.get(items, index + 1)
					|> (#Some(c) ? c.kind == "comment" && c.at.line == t.at.line) { c.text }
					 & (_) { "" }
				rest = index + @if(trailing == "", 1, 2)
				p = token(t.text, t.kind, starts, blank, lists.to_array(lists.reverse(above)), trailing)
				@if(index == end, (lists.to_array(lists.reverse(before)), p, rest), @if(t.close == 0, {
					next(rest, #Nil(), #Cons(p, before))
				}, {
					(body, close, stop) = inside(rest, t.close)
					group = #Piece(..p, body = body, close = #Some(close))
					next(stop, #Nil(), #Cons(group, before))
				}))
			})
		}
		next(begin, #Nil(), #Nil())
	}
	(body, end, _) = inside(0, arrays.length(items) - 1)
	(body, end)
}

// comma inserts a separator before a trailing comment.
comma = (comment : String) -> #Piece { token(",", "symbol", #False(), #False(), arrays.of(), comment) }

// last is the token immediately before the next item.
last = (p : #Piece) -> #Piece { options.default_value(p.close, p) }

// after attaches a comment to the last token.
after = (p : #Piece, text : String) -> #Piece {
	p.close
	|> (#Some(end)) { #Piece(..p, close = #Some(#Piece(..end, after = text))) }
	 & (#None()) { #Piece(..p, after = text) }
}

// apart says that the author left a blank line before this item.
apart = (p : #Piece) -> Bool { p.blank || arrays.exists(p.above, (note) { note.blank }) }

// separate leaves a blank line before an item and its comments.
separate = (p : #Piece) -> #Piece {
	@if(apart(p), #Piece(..p, starts = #True()), {
		p.above
		|> arrays.first
		|> (#None()) { #Piece(..p, starts = #True(), blank = #True()) }
		 & (#Some(first)) {
			notes = arrays.set(p.above, 0, (text = first.text, blank = #True()))
			#Piece(..p, starts = #True(), above = notes)
		 }
	})
}

// broken says that this token begins a new line.
broken = (p : #Piece) -> Bool { p.starts || not(arrays.is_empty(p.above)) }

// closes recognizes a closing bracket in the flattened text.
closes = (p : #Piece) -> Bool { p.text == ")" || p.text == "]" || p.text == "}" }

// value recognizes the end of an expression.
value = (p : #Piece) -> Bool { p.kind != "symbol" || closes(p) }

// separates says that a line break between two tokens implies a semicolon [3.4].
separates = (left : #Piece, right : #Piece) -> Bool {
	value(left) && { right.kind != "symbol" || options.is_some(right.close) || right.text == "@" || right.text == "~" || right.text == "`" }
}
