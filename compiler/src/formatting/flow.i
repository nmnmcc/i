// SPDX-License-Identifier: GPL-3.0-or-later

// Keep the author's choice of where to break a long expression. At
// each bracket depth, decide which other breaks that choice implies.

(
	compiler/formatting/header,
	(#Piece, broken, last, separate, separates) = compiler/formatting/pieces,
	(runs, statements, trailing) = compiler/formatting/separators,
)

(
	arrange,
)

start = (p : #Piece) -> #Piece { #Piece(..p, starts = #True()) }

branches = (step : Array[#Piece]) -> Array[#Piece] {
	multiline = arrays.exists(step, (p) { p.text == "&" && p.starts })
	@if(not(multiline), step, {
		defines = arrays.at(step, 0).text == "="
		arrays.map_indexed(step, (i, p) {
			@if(p.text == "&" || p.text == "|>" || { defines && i == 1 }, start(p), p)
		})
	})
}

pipeline = (items : Array[#Piece]) -> Array[#Piece] {
	steps = runs(items, (_, p) { p.text == "|>" })
	body = arrays.flat_map(steps, branches)
	many = arrays.exists(body, (p) { p.text == "|>" && p.starts })
	@if(many, arrays.map(body, (p) { @if(p.text == "|>", start(p), p) }), body)
}

statement = (items : Array[#Piece], i : Int, p : #Piece) -> Bool {
	p.starts && separates(last(arrays.at(items, i - 1)), p)
}

chains = (items : Array[#Piece], block : Bool) -> Array[#Piece] {
	segments = runs(items, (i, p) {
		p.text
		|> (_ : "," | "=" | ";" | "?") { #True() }
		 & (_) { block && statement(items, i, p) }
	})
	arrays.flat_map(segments, pipeline)
}

list = (p : #Piece, body : Array[#Piece], end : #Piece) -> (Array[#Piece], #Piece) {
	@if(arrays.is_empty(body), {
		empty = p.after == "" && arrays.is_empty(end.above)
		(body, @if(empty, #Piece(..end, starts = #False(), blank = #False()), end))
	}, @if(broken(end) || arrays.exists(body, broken), {
		rows = arrays.map_indexed(body, (i, item) {
			@if(i == 0 || arrays.at(body, i - 1).text == ",", start(item), item)
		})
		guard = arrays.exists(body, (item) { item.text == "?" })
		@if(guard, (rows, start(end)), trailing(rows, start(end), #True()))
	}, trailing(body, end, #False())))
}

// A break anywhere in a block moves its body to its own line. In a
// list, a nested list gets to choose its layout independently.
group = (p : #Piece) -> #Piece {
	p.close
	|> (#None()) { p }
	 & (#Some(end)) {
		block = p.text == "{"
		(open, items, stop) = @if(block, {
			// A comment on a leading semicolon can belong to the opening brace.
			brace = #Piece(..p, body = arrays.of(), close = #None())
			(kept, closing) = statements(arrays.append(arrays.of(brace), p.body), end)
			(arrays.at(kept, 0), arrays.skip(kept, 1), closing)
		}, (p, p.body, end))
		steps = chains(items, block)
		(rows, close) = @if(block, (steps, stop), list(p, steps, stop))
		body = arrays.map(rows, group)
		many = open.after != "" || broken(close) || arrays.exists(body, (item) { broken(item) || item.many })
		@if(block && many, {
			contents = arrays.first(body)
				|> (#Some(first)) { arrays.set(body, 0, start(first)) }
				 & (#None()) { body }
			#Piece(..open, body = contents, close = #Some(start(close)), many = #True())
		}, #Piece(..open, body = body, close = #Some(close), many = many))
	 }
}

definitions = (items : Array[#Piece]) -> Array[#Piece] {
	groups = runs(items, (i, p) { statement(items, i, p) })
	many = arrays.map(groups, (body) {
		arrays.exists(body, (p) { p.many }) || arrays.exists(arrays.skip(body, 1), broken)
	})
	arrays.concat(arrays.map_indexed(groups, (i, body) {
		@if(i > 0 && { arrays.at(many, i) || arrays.at(many, i - 1) }, {
			arrays.set(body, 0, separate(arrays.at(body, 0)))
		}, body)
	}))
}

// arrange keeps grouped definitions together and puts a blank line
// on each side of a definition that occupies more than one line.
arrange = (body : Array[#Piece], end : #Piece, imports : Bool, exports : Bool) -> (Array[#Piece], #Piece) {
	(items, stop) = statements(body, end)
	count = @if(imports, 1, 0) + @if(exports, 1, 0)
	ordered = arrays.map_indexed(items, (i, p) {
		item = @if(i > 0 && i <= count, separate(p), p)
		@if(i < count && p.text == "(", header.arrange(item, imports && i == 0), item)
	})
	nested = arrays.map(chains(ordered, #True()), group)
	values = definitions(arrays.skip(nested, count))
	(arrays.append(arrays.take(nested, count), values), stop)
}
