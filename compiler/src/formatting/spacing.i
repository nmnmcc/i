// SPDX-License-Identifier: GPL-3.0-or-later

// A line has an indentation in tabs, a possible offset in spaces and
// the text of the code. Align names before calculating branch offsets.

(
	(#Line) = compiler/formatting/lines,
	(#Piece, closes, value) = compiler/formatting/pieces,
	(runs) = compiler/formatting/separators,
	(cell, table) = compiler/tables,
)

(
	width,
	join,
)

// width counts a surrogate pair as one character.
width = (text : String) -> Int {
	next = (i : Int, n : Int) -> Int {
		@if(i == strings.length(text), n, {
			c = strings.code_at(text, i)
			next(i + 1, n + @if(c >= 56320 && c < 57344, 0, 1))
		})
	}
	next(0, 0)
}

space = (left : #Piece, right : #Piece, path : Bool, binary : Bool) -> Bool {
	a = left.text
	b = right.text
	a
	|> ("..") { b == "=" }
	 & (_ : "(" | "[" | "." | "@" | "`" | "~") { #False() }
	 & ("{" ? b == "}") { #False() }
	 & (_) {
		b
		|> (_ : ")" | "]" | "," | ";" | ".") { #False() }
		 & (_ : "(" | "[" ? value(left)) { #False() }
		 & (_ ? path && { a == "/" || b == "/" }) { #False() }
		 & (_) { a != "-" || binary }
	 }
}

names = (lines : Array[#Line]) -> Array[Int] {
	groups = runs(lines, (i, row) {
		previous = arrays.at(lines, i - 1)
		not(row.named && previous.named) || row.indent != previous.indent ||
			arrays.at(row.items, 1).text != arrays.at(previous.items, 1).text
	})
	arrays.flat_map(groups, (group) {
		@if(arrays.length(group) == 1, arrays.of(0), {
			lengths = arrays.map(group, (line) { width(arrays.at(line.items, 0).text) })
			longest = options.or_panic(arrays.max(lengths))
			arrays.map(lengths, (length) { longest - length })
		})
	})
}

// join spaces the tokens. An ampersand starts two columns before the
// opening parenthesis of the first branch. Move that branch if needed.
join = (lines : Array[#Line], imports : Bool) -> Array[#Line] {
	moved = sets.from_array(arrays.choose(lines, (line) {
		line.align |> (#Some(at) ? at.index == 0) { #Some(at.line) } & (_) { #None() }
	}))
	gaps = names(lines)
	pads = table[Int, Int]()
	columns = table[(Int, Int), Int]()
	previous = cell[Bool](#False())
	depth = cell[Int](0)
	header = cell(imports)
	arrays.map_indexed(lines, (i, line) {
		pad = line.align
			|> (_ ? line.closes >= 0) { pads.get(line.closes) }
			 & (#Some(at)) { math.max(0, columns.get((at.line, at.index)) - 2) }
			 & (_) { @if(sets.contains(moved, i), 2, 0) }
		pads.put(i, pad)
		parts = coroutines.collect((emit : (String) -> ()) {
			next = (j : Int, column : Int) -> () {
				arrays.get(line.items, j)
				|> (#None()) { () }
				 & (#Some(p)) {
					gap = @if(j == 0, 0, {
						left = arrays.at(line.items, j - 1)
						binary = left.text == "-" && @if(j == 1, previous.get(), value(arrays.at(line.items, j - 2)))
						@if(space(left, p, header.get(), binary), 1 + @if(j == 1, arrays.at(gaps, i), 0), 0)
					})
					@if(gap > 0, emit(strings.repeat(" ", gap)), ())
					emit(p.text)
					@if(p.branch, columns.put((i, j), column + gap), ())
					@if(header.get(), {
						delta = @if(options.is_some(p.close), 1, @if(closes(p), -1, 0))
						n = depth.update((old) { old + delta })
						@if(n == 0 && closes(p), header.put(#False()), ())
					}, ())
					next(j + 1, column + gap + width(p.text))
				 }
			}
			next(0, pad)
		})
		options.each(arrays.last(line.items), (p) { previous.put(value(p)) })
		#Line(..line, pad = pad, text = strings.concat(parts))
	})
}
