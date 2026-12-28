// SPDX-License-Identifier: GPL-3.0-or-later

// The mutable state of the interpreter: a heap of locations, and the locations of the global names. The state is a
// service, so the types show which functions read or change it.

(
	(Env, Value) = lisp/values,
)

(
	Memory,
	empty,
	allocate,
	load,
	save,
	define,
	global,
)

Memory = (globals = Env, heap = #Map[Int, Value])

empty : Memory = (globals = maps.empty(), heap = maps.empty())

// A new location that holds the value. Locations are never freed, so the size of the heap is the next one.
allocate = (value : Value) <- (memory : #State[Memory]) {
	now = memory.get()
	location = maps.size(now.heap)
	memory.put((..now, heap = maps.insert(now.heap, location, value)))
	location
}

load = (location : Int) <- (memory : #State[Memory]) {
	maps.get(memory.get().heap, location) |> options.or_panic
}

save = (location : Int, value : Value) <- (memory : #State[Memory]) {
	now = memory.get()
	memory.put((..now, heap = maps.insert(now.heap, location, value)))
}

define = (name : String, value : Value) <- (memory : #State[Memory]) {
	location = allocate(value)
	now = memory.get()
	memory.put((..now, globals = maps.insert(now.globals, name, location)))
}

// The location of a global name, if it is defined.
global = (name : String) <- (memory : #State[Memory]) {
	maps.get(memory.get().globals, name)
}
