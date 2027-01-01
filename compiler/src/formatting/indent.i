// SPDX-License-Identifier: GPL-3.0-or-later

// Each open bracket remembers a base indentation and the indentation
// of the statement that a continuation belongs to. Brackets opened on
// the same line increase the indentation only once.

(
	(#Line, Position) = compiler/formatting/lines,
	(#Piece, closes, separates, value) = compiler/formatting/pieces,
)

(
	apply,
)

#Level = (
	outer     = Option[#Level],
	open      = String,
	line      = Int,
	index     = Int,
	base      = Int,
	opened    = Int,
	statement = Int,
	anchor    = Int,
	defines   = Bool,
	branch    = Option[Position],
)

level = (outer : Option[#Level], text : String, line : Int, index : Int, opened : Int, anchor : Int) -> #Level {
	#Level(
		outer     = outer,
		open      = text,
		line      = line,
		index     = index,
		base      = opened + 1,
		opened    = opened,
		statement = anchor,
		anchor    = anchor,
		defines   = #False(),
		branch    = #None(),
	)
}

definition = (items : Array[#Piece]) -> Bool {
	next = (i : Int, depth : Int) -> Bool {
		i < arrays.length(items) - 1 && {
			p = arrays.at(items, i)
			@if(depth == 0 && p.text == "=", #True(), {
				delta = @if(options.is_some(p.close), 1, @if(closes(p), -1, 0))
				next(i + 1, depth + delta)
			})
		}
	}
	next(0, 0)
}

statement = (top : #Level, previous : Option[#Piece], first : #Piece) -> Bool {
	previous
	|> (#None()) { #True() }
	 & (#Some(p)) {
		options.is_some(p.close) || p.text == "," || p.text == ";" ||
			{ { top.open == "" || top.open == "{" } && separates(p, first) }
	 }
}

// Leading closing brackets line up with their innermost opener.
position = (line : #Line, first : #Piece, top : #Level, previous : Option[#Piece]) -> (#Line, #Level, Int) {
	first.text
	|> (_ ? closes(first)) {
		pop = (current : #Level, i : Int) -> (#Level, Int) {
			arrays.get(line.items, i)
			|> (#Some(p) ? closes(p)) { pop(options.or_panic(current.outer), i + 1) }
			 & (_) { (current, i) }
		}
		(outer, rest) = pop(top, 0)
		row = #Line(..line, indent = top.opened, closes = top.line)
		(row, #Level(..outer, anchor = top.opened, defines = #False()), rest)
	}
	 & (_ ? statement(top, previous, first)) {
		group = #Level(..top, branch = #None(), statement = top.base, anchor = top.base, defines = definition(line.items))
		(#Line(..line, indent = top.base), group, 0)
	 }
	 & ("&" ? options.is_some(top.branch)) {
		n = options.or_panic(top.branch).indent
		(#Line(..line, indent = n, align = top.branch), #Level(..top, anchor = n, defines = #False()), 0)
	 }
	 & (_ : "&" | "|>") {
		more = @if(top.defines && first.text == "|>", 1, 0)
		n = math.max(top.base, top.anchor + more)
		(#Line(..line, indent = n), #Level(..top, anchor = n, defines = #False()), 0)
	 }
	 & (_ ? not(value(options.or_panic(previous)))) {
		n = math.max(top.base, top.statement + 1)
		(#Line(..line, indent = n), #Level(..top, anchor = n, defines = definition(line.items)), 0)
	 }
	 & (_) { (#Line(..line, indent = math.max(top.base, top.anchor + 1)), top, 0) }
}

brackets = (line : #Line, number : Int, inside : #Level, start : Int) -> #Level {
	next = (i : Int, current : #Level, opened : Int) -> #Level {
		arrays.get(line.items, i)
		|> (#None()) { current }
		 & (#Some(p)) {
			top = p.text
				|> (_ : "," | "=" | ";" | "?" | "|>") { #Level(..current, branch = #None()) }
				 & (_ ? p.branch && not(options.is_some(current.branch))) {
					point = (line = number, index = i, indent = line.indent)
					#Level(..current, branch = #Some(point))
				 }
				 & (_) { current }
			@if(options.is_some(p.close), {
				anchor = opened + @if(i + 1 == arrays.length(line.items), 1, 0)
				next(i + 1, level(#Some(top), p.text, number, i, opened, anchor), opened)
			}, @if(closes(p), {
				next(i + 1, options.or_panic(top.outer), math.min(opened, top.opened))
			}, next(i + 1, top, opened)))
		 }
	}
	first = arrays.at(line.items, 0).text
	next(start, inside, @if(first == "<-" || first == "->", inside.anchor, line.indent))
}

named = (items : Array[#Piece], inside : #Level, top : #Level) -> Bool {
	inside.open == "(" && inside.line == top.line && inside.index == top.index &&
		arrays.length(items) >= 3 && arrays.at(items, 0).kind != "symbol" && {
			word = arrays.at(items, 1).text
			word == "=" || word == ":"
		}
}

// apply records indentation in tabs and any alignment with an earlier line.
apply = (lines : Array[#Line]) -> Array[#Line] {
	coroutines.collect((emit : (#Line) -> ()) {
		next = (i : Int, top : #Level, previous : Option[#Piece]) -> () {
			arrays.get(lines, i)
			|> (#None()) { () }
			 & (#Some(row)) {
				arrays.first(row.items)
				|> (#None()) {
					emit(row)
					next(i + 1, top, previous)
				}
				 & (#Some(first)) {
					(line, inside, start) = position(row, first, top, previous)
					after = brackets(line, i, inside, start)
					emit(#Line(..line, named = named(line.items, inside, after)))
					next(i + 1, after, arrays.last(line.items))
				 }
			 }
		}
		next(0, level(#None(), "", -1, -1, -1, 0), #None())
	})
}
