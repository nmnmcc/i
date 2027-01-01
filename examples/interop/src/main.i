// SPDX-License-Identifier: GPL-3.0-or-later

// Calls what the other modules export, including functions written in C.

(
	(#Counter) = interop/callbacks,
	(#Machine) = interop/machines,
	interop/native,
	(#Circle, #Square) = interop/shapes,
)

main = () {
	print(show((native.sqrt(2.0), native.max(3, 9), native.pi())))
	print(native.to_upper("interop"))
	letters = native.split("b,ccc,a", ",")
	print(native.join(native.sort(letters), "+"))
	print(show((native.longest(letters), native.longest(arrays.of()), letters)))
	builder = native.builder()
	_ = native.append(native.append(builder, "Hello, "), "i")
	print(native.contents(builder))
	native.dispose(native.disposable(() { print("disposed") }))

	print(show((callbacks.quadruple(10), callbacks.sum(arrays.of(1, 2, 3)), callbacks.clamped(50))))
	print(callbacks.shout(callbacks.greet("i")))
	callbacks.repeat(2, (index) { print("callback " <> show(index)) })
	print(callbacks.page)
	print(show(callbacks.pick()))
	print(callbacks.status() <- (#Counter(next = () { 9 })))

	print(show((shapes.area(#Square(side = 1.5)), shapes.scaled(#Circle(radius = 1.0), 2.0))))
	print(show((shapes.measure("2.5 cm"), shapes.measure("cm"), shapes.largest(arrays.of(1.0, 3.0)))))

	machine = machines.live()
	print(show((machine.has_directory("."), machines.fits(1) <- (machine))))
	print(show(machines.fits(100) <- (#Machine(processors = () { 8 }, has_directory = (_) { #False() }))))
}
