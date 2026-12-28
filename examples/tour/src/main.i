// SPDX-License-Identifier: GPL-3.0-or-later

// A tour of i. A name of another module is written after the name of the module, as in 'recursion.sum', unless the
// import lists the name.

(
	tour/calls,
	tour/numbers,
	tour/recursion,
	(#User) = tour/services,
	(#Circle, #Rectangle) = tour/shapes,
)

main = () {
	print(show(shapes.area(#Circle(radius = 1.0))))
	print(show(shapes.area(#Rectangle(width = 2.0, height = 3.5))))

	print(show(numbers.hours("friday")))
	print(numbers.percent(3, 4) <> ", " <> numbers.percent(3, 0))
	print(show(numbers.larger((1815, "Ada"), (1912, "Alan"))))

	print(calls.link("/books", page = 2, size = 50))
	print(calls.name_of((name = "Ada", born = 1815)))

	print(show(recursion.sum(10000000, total = 0)))
	print(show(recursion.is_even(1000001)))

	// 'main' receives the console, so this program can print. It provides a clock of its own, which reads 42, instead
	// of the real one, so the program prints the same in every run.
	print(clock.virtual(42, () { services.stamp("started") }))
	print(services.greet() <- (#User(name = () { "i" })))

	// 'catch' provides the failure service, and returns what happened.
	print(show(catch(() { services.half(10) })))
	print(show(catch(() { services.half(7) })))

	// Arrays and the other collections are in the standard library.
	squares = arrays.map(arrays.range(0, 6), (n) { n * n })
	print(show(squares))
	print(show(arrays.fold(squares, 0, (total, square) { total + square })))
	print(show(arrays.get(squares, 10)))
}
