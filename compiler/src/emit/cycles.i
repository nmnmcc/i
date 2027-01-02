// SPDX-License-Identifier: GPL-3.0-or-later

// Find the functions that can come to call themselves. Only these ask whether another task waits, or whether their task is
// cancelled, because no others can run for long. A function that takes a value from a queue and passes it on must not ask
// in between: a task that is cancelled there would lose the value.

(
	(#Function, #Jump, #Set, visit) = compiler/emit/code,
	(cell, counter, table) = compiler/tables,
)

(
	cycles,
)

// A call of an unknown function can reach each function that is used as a value.
unknown = "?"

// cycles returns whether an entry is one of a group of functions that all reach each other. It visits each function and
// each call once, as Tarjan describes: a function that reaches none that was visited before it, and is still open, is the
// first of its group.
cycles = (functions : Array[#Function]) -> (String) -> Bool {
	calls = table[String, Array[String]]()
	arrays.each(functions, (f) { calls.put(f.id, arrays.of()) })
	arrays.each(functions, (f) {
		found = table[String, ()]()
		note = (id : String) { found.put(@if(calls.has(id), id, unknown), ()) }
		visit(f.steps, (s) { s |> (x : #Jump) { note(x.id) } & (x : #Set ? x.from != "") { note(x.from) } & (_) { () } })
		calls.put(f.id, maps.keys(found.read()))
	})
	calls.put(unknown, arrays.map(arrays.filter(functions, (f) { f.open }), (f) { f.id }))
	numbers = table[String, Int]()
	repeated = table[String, ()]()
	waiting = cell[List[String]](#Nil())
	open = table[String, ()]()
	next = counter()
	// close ends a group at its first function.
	close = (first : String, alone : Bool) -> () {
		waiting.get()
		|> (#Cons(id, rest)) {
			waiting.put(rest)
			open.remove(id)
			@if(alone && id == first, (), repeated.put(id, ()))
			@if(id == first, (), close(first, #False()))
		}
		 & (#Nil()) { () }
	}
	// reach returns the lowest number that a function reaches.
	reach = (id : String) -> Int {
		number = next()
		numbers.put(id, number)
		open.put(id, ())
		waiting.put(#Cons(id, waiting.get()))
		to = calls.get(id)
		lowest = arrays.fold(to, number, (low, other) {
			numbers.find(other)
			|> (#None()) { math.min(low, reach(other)) }
			 & (#Some(n) ? open.has(other)) { math.min(low, n) }
			 & (_) { low }
		})
		@if(lowest == number, close(id, not(arrays.contains(to, id))), ())
		lowest
	}
	arrays.each(functions, (f) {
		@if(numbers.has(f.id), (), {
			_ = reach(f.id)
			()
		})
	})
	repeated.has
}
