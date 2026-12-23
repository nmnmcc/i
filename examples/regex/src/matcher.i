// SPDX-License-Identifier: GPL-3.0-or-later

// Runs all the threads of a program side by side, one character at a time.

(
	(#Jump, #Read, #Split, Instruction) = regex/compiler,
	(#Class) = regex/syntax,
)

(
	matches,
)

// Adds a thread, and every thread that it leads to without reading a character.
follow = (program : Array[Instruction], threads : #Set[Int], at : Int) -> #Set[Int] {
	@if(sets.contains(threads, at), threads, {
		seen = sets.add(threads, at)
		arrays.get(program, at)
		|> (#Some(#Split(x, y))) { follow(program, follow(program, seen, at + x), at + y) }
		 & (#Some(#Jump(x))) { follow(program, seen, at + x) }
		 & (_) { seen }
	})
}

accepts = (#Class(negated, ranges), c : String) {
	listed = arrays.exists(ranges, (range) { compare(range.0, c) <= 0 && compare(c, range.1) <= 0 })
	listed != negated
}

// The threads that are left after one character.
step = (program : Array[Instruction], threads : #Set[Int], c : String) {
	sets.fold(threads, sets.empty(), (next : #Set[Int], at : Int) {
		arrays.get(program, at)
		|> (#Some(#Read(class))) { @if(accepts(class, c), follow(program, next, at + 1), next) }
		 & (_) { next }
	})
}

// Whether the whole text matches.
matches = (program : Array[Instruction], text : String) {
	initial = follow(program, sets.empty(), 0)
	threads = arrays.fold(strings.chars(text), initial, (threads, c) { step(program, threads, c) })
	sets.contains(threads, arrays.length(program))
}
