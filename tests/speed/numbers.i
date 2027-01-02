// SPDX-License-Identifier: GPL-3.0-or-later

// Adds one to each of 10,000 integers, 2,000 times. Each time makes a new array.

repeated = (items : Array[Int], times : Int) -> Array[Int] {
	@if(times == 0, items, repeated(arrays.map(items, (x) { x + 1 }), times - 1))
}

main = () { print(show(arrays.sum(repeated(arrays.range(0, 10000), 2000)))) }
