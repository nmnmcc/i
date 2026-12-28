// SPDX-License-Identifier: GPL-3.0-or-later

// The memory of the interpreter: a heap of locations, and the locations of the global names. It changes only through
// the service '#Machine', so the types of the functions that use it show it.

(
	(Env, Value) = lisp/values,
)

(
	#Machine(..),
	live,
)

// A #Machine keeps the values of a program.
#Machine = (
	// allocate returns a new location, which holds 'value'. Locations are never freed.
	allocate = (value : Value) -> Int,
	// load returns the value in a location that 'allocate' returned.
	load = (location : Int) -> Value,
	// save puts 'value' into a location that 'allocate' returned.
	save = (location : Int, value : Value) -> (),
	// define gives the global name 'name' a new location with 'value'.
	define = (name : String, value : Value) -> (),
	// global returns the location of a global name, if it is defined.
	global = (name : String) -> Option[Int],
)

// Memory is what a machine keeps.
Memory = (globals = Env, heap = #Map[Int, Value])

// live runs 'body' with a machine whose memory is empty at first.
live = [A, N](body : () <- (..N, #Machine) -> A) -> A {
	empty : Memory = (globals = maps.empty(), heap = maps.empty())
	states.cell(empty, (read : () -> Memory, _ : (Memory) -> (), change : ((Memory) -> Memory) -> Memory) -> A {
		// A new location is the size of the heap before the value is in it.
		allocate = (value : Value) -> Int {
			after = change((memory) { (..memory, heap = maps.insert(memory.heap, maps.size(memory.heap), value)) })
			maps.size(after.heap) - 1
		}
		body() <- (#Machine(
			allocate = allocate,
			load     = (location) { options.or_panic(maps.get(read().heap, location)) },
			save = (location, value) {
				_ = change((memory) { (..memory, heap = maps.insert(memory.heap, location, value)) })
				()
			},
			define = (name, value) {
				location = allocate(value)
				_ = change((memory) { (..memory, globals = maps.insert(memory.globals, name, location)) })
				()
			},
			global = (name) { maps.get(read().globals, name) },
		))
	})
}
