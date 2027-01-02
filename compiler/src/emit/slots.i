// SPDX-License-Identifier: GPL-3.0-or-later

// Sets of the slots of one function. 32 slots share an integer, so that a copy and a union are cheap also for a function
// with many slots.

(
	(cell) = compiler/tables,
	(bit_and, bit_or, bit_xor, shift_left) = std/primitives/values,
)

(
	#Flags(..),
	flags,
)

// A #Flags is a set of slots. 'either' runs two actions from the same state and joins what they leave.
#Flags = (
	has    = (Int) -> Bool,
	set    = (Int) -> (),
	clear  = (Int) -> (),
	reset  = () -> (),
	all    = () -> Array[Int],
	either = (() -> (), () -> ()) -> (),
)

// flags makes an empty set for slots below 'size'.
flags = (size : Int) -> #Flags {
	none = arrays.repeat[Int](0, size / 32 + 1)
	words = cell(none)
	bit = (i : Int) -> Int { shift_left(1, i % 32) }
	has = (i : Int) -> Bool { bit_and(arrays.at(words.get(), i / 32), bit(i)) != 0 }
	// The cell gives up its array while it changes. An array with one owner changes in place.
	turn = (i : Int) -> () {
		now = words.get()
		word = bit_xor(arrays.at(now, i / 32), bit(i))
		words.put(none)
		words.put(arrays.set(now, i / 32, word))
	}
	#Flags(
		has   = has,
		set   = (i) { @if(has(i), (), turn(i)) },
		clear = (i) { @if(has(i), turn(i), ()) },
		reset = () { words.put(none) },
		all   = () { arrays.filter(arrays.range(0, size), has) },
		either = (first, second) {
			before = words.get()
			first()
			one = words.get()
			words.put(before)
			second()
			words.put(arrays.map(arrays.zip(one, words.get()), ((a, b)) { bit_or(a, b) }))
		},
	)
}
