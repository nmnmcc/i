// SPDX-License-Identifier: GPL-3.0-or-later

// Runs all the threads of a program side by side, one character at a time.

(
	(#Jump, #Read, #Split, Instruction) = regex/compiler,
	(#Class) = regex/syntax,
)

(
	matches,
)

// matches reports whether 'program' matches the whole of 'text'.
matches = (program : Array[Instruction], text : String) -> Bool {
	initial = follow(program, sets.empty(), 0)
	threads = arrays.fold(strings.chars(text), initial, (threads, character) { step(program, threads, character) })
	sets.contains(threads, arrays.length(program))
}

// follow adds the thread at 'index', and every thread that it leads to without reading a character.
follow = (program : Array[Instruction], threads : #Set[Int], index : Int) -> #Set[Int] {
	@if(sets.contains(threads, index), threads, {
		seen = sets.add(threads, index)
		arrays.get(program, index)
		|> (#Some(#Split(first, second))) { follow(program, follow(program, seen, index + first), index + second) }
		 & (#Some(#Jump(offset))) { follow(program, seen, index + offset) }
		 & (#Some(#Read(_))) { seen }
		 // A thread at the end of the program has matched.
		 & (#None()) { seen }
	})
}

accepts = (#Class(negated, ranges), character : String) -> Bool {
	is_listed = arrays.exists(ranges, (range) {
		compare(range.low, character) <= 0 && compare(character, range.high) <= 0
	})
	is_listed != negated
}

// step returns the threads that are left after one character.
step = (program : Array[Instruction], threads : #Set[Int], character : String) -> #Set[Int] {
	sets.fold(threads, sets.empty(), (next, index) {
		arrays.get(program, index)
		|> (#Some(#Read(class))) { @if(accepts(class, character), follow(program, next, index + 1), next) }
		 & (_) { next }
	})
}
