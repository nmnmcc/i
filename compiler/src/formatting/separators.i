// SPDX-License-Identifier: GPL-3.0-or-later

// A separator can carry a trailing comment or have comments of its own.
// Keep them when inserting and removing punctuation.

(
	(#Piece, after, comma, last, separates) = compiler/formatting/pieces,
)

(
	statements,
	trailing,
	runs,
)

// runs splits a sequence at the start of each new group.
runs = [A](items : Array[A], starts : (Int, A) -> Bool) -> Array[Array[A]] {
	coroutines.collect((emit : (Array[A]) -> ()) {
		next = (begin : Int, index : Int) -> () {
			@if(index >= arrays.length(items), {
				@if(begin == arrays.length(items), (), emit(arrays.skip(items, begin)))
			}, @if(starts(index, arrays.at(items, index)), {
				emit(arrays.slice(items, begin, index - begin))
				next(index, index + 1)
			}, next(begin, index + 1)))
		}
		next(0, 1)
	})
}

remove = (before : List[#Piece], p : #Piece, next : #Piece) -> (List[#Piece], #Piece) {
	(kept, notes) = before
		|> (#Cons(a, rest) ? p.after != "" && last(a).after == "") {
			(#Cons(after(a, p.after), rest), p.above)
		}
		 & (_ ? p.after == "") { (before, p.above) }
		 & (_) { (before, arrays.append(p.above, arrays.of((text = p.after, blank = #False())))) }
	(kept, #Piece(..next, above = arrays.append(notes, next.above)))
}

// statements puts each statement on its own line. Keep a semicolon if
// a line break alone would continue the statement, as before a minus.
statements = (body : Array[#Piece], end : #Piece) -> (Array[#Piece], #Piece) {
	next = (before : List[#Piece], rest : List[#Piece]) -> (Array[#Piece], #Piece) {
		rest
		|> (#Cons(p, #Cons(b, more)) ? p.text == ";") {
			between = before
				|> (#Cons(a, _)) { last(a).text != "{" && a.text != ";" && b.text != ";" && b.kind != "end" && b.text != "}" }
				 & (_) { #False() }
			right = #Piece(..b, starts = b.starts || between || p.starts || p.after != "")
			needed = between && not(separates(last(options.or_panic(lists.head(before))), right))
			(kept, following) = @if(needed, (#Cons(p, before), right), remove(before, p, right))
			next(kept, #Cons(following, more))
		}
		 & (#Cons(stop, #Nil())) { (lists.to_array(lists.reverse(before)), stop) }
		 & (#Cons(p, more)) { next(#Cons(p, before), more) }
		 & (#Nil()) { panic("Missing end of block.") }
	}
	next(#Nil(), lists.from_array(arrays.append(body, arrays.of(end))))
}

// trailing adds a comma to a multiline list and removes it from a short one.
trailing = (body : Array[#Piece], end : #Piece, wanted : Bool) -> (Array[#Piece], #Piece) {
	i = arrays.length(body) - 1
	arrays.last(body)
	|> (#Some(p) ? wanted && p.text != ",") {
		kept = arrays.set(body, i, after(p, ""))
		(arrays.append(kept, arrays.of(comma(last(p).after))), end)
	}
	 & (#Some(p) ? not(wanted) && p.text == "," && i > 0) {
		(before, closing) = remove(#Cons(arrays.at(body, i - 1), #Nil()), p, end)
		kept = arrays.set(arrays.take(body, i), i - 1, options.or_panic(lists.head(before)))
		(kept, closing)
	 }
	 & (_) { (body, end) }
}
