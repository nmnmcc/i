// SPDX-License-Identifier: GPL-3.0-or-later

// A tour of i. A name of another module is written after the name of the module, as in
// 'recursion.sum', unless the import lists the name.

(
	(area, #Circle, #Rectangle) = tour/shapes,
	tour/recursion,
	(#Clock, stamp, half) = tour/services,
)

main = () {
	print(show(area(#Circle(radius = 1.0))))
	print(show(area(#Rectangle(width = 2.0, height = 3.5))))

	print(show(recursion.sum(10000000, 0)))
	print(show(recursion.even(1000001)))

	// The caller provides the clock.
	print(stamp("started") <- (#Clock(now = () { 42 })))

	// 'catch' provides the failure service, and returns what happened.
	print(show(catch(() { half(10) })))
	print(show(catch(() { half(7) })))

	// Arrays and the other collections are in the standard library.
	squares = arrays.map(arrays.range(0, 6), (n) { n * n })
	print(show(squares))
	print(show(arrays.fold(squares, 0, (a, b) { a + b })))
	print(show(arrays.get(squares, 10)))
}
