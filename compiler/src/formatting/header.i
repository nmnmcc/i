// SPDX-License-Identifier: GPL-3.0-or-later

// Only imports change order. Declaration order in an export group is
// also the order in which a module's tests run [5.7].

(
	(#Piece, apart, separate) = compiler/formatting/pieces,
	(runs, trailing) = compiler/formatting/separators,
)

(
	arrange,
)

names = (p : #Piece) -> #Piece {
	@if(p.text != "(", p, {
		words = arrays.choose(p.body, (item) { @if(item.kind == "symbol", #None(), #Some(item.text)) })
		sorted = arrays.sort(words)
		body = arrays.map_indexed(p.body, (i, item) {
			@if(item.kind == "symbol", item, #Piece(..item, text = arrays.at(sorted, i / 2)))
		})
		#Piece(..p, body = body)
	})
}

Item = Array[#Piece]

path = (item : Item) -> String {
	start = arrays.fold(arrays.indexed(item), 0, (from, (i, p)) { @if(p.text == "=", i + 1, from) })
	strings.concat(arrays.map(arrays.slice(item, start, arrays.length(item) - start - 1), (p) { p.text }))
}

order = (items : Array[Item]) -> Array[Item] {
	groups = runs(items, (_, item) { apart(arrays.at(item, 0)) })
	arrays.concat(arrays.map_indexed(groups, (i, group) {
		sorted = arrays.sort_by(group, path)
		arrays.map_indexed(sorted, (j, item) {
			p = arrays.at(item, 0)
			notes = arrays.map(p.above, (note) { (text = note.text, blank = #False()) })
			first = #Piece(..p, blank = #False(), above = notes)
			arrays.set(item, 0, @if(i > 0 && j == 0, separate(first), first))
		})
	}))
}

// arrange keeps comments with their item. A blank line separates
// groups of imports that the author wants to keep distinct.
arrange = (group : #Piece, imports : Bool) -> #Piece {
	(body, close) = trailing(group.body, options.or_panic(group.close), #True())
	items = runs(body, (i, _) { arrays.at(body, i - 1).text == "," })
	sorted = @if(imports, order(items), items)
	entries = arrays.flat_map(sorted, (item) {
		arrays.map_indexed(item, (i, p) {
			p.text
			|> (",") { #Piece(..p, starts = #False(), blank = #False()) }
			 & (_ ? i == 0) { #Piece(..names(p), starts = #True()) }
			 & ("(" ? imports) { names(p) }
			 & (_) { p }
		})
	})
	#Piece(..group, body = entries, close = #Some(#Piece(..close, starts = #True())))
}
