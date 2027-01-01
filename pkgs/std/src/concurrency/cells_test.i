// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/states,
	std/testing,
)

(
	a_cell_keeps_a_function_that_uses_the_cell,
)

Entry = (value = Int, read = () -> Int)

// The function stored in the cell reaches the cell through 'get'. It also escapes to the caller.
remember = (value : Int) -> () -> Int {
	initial : Entry = (value = 0, read = () { 0 })
	states.cell(initial, (get, put, _) {
		put((value = value, read = () { get().value }))
		get().read
	})
}

a_cell_keeps_a_function_that_uses_the_cell = () {
	kept = arrays.init(1024, remember)
	arrays.each(arrays.range(0, 4096), (index) {
		_ = remember(index)
		()
	})
	testing.equal(arrays.map(kept, (read) { read() }), arrays.range(0, 1024))
}
