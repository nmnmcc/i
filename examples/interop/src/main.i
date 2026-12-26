// SPDX-License-Identifier: GPL-3.0-or-later

// Calls what the other modules export.

(
	(#Clock) = interop/callbacks,
	interop/dotnet,
	(#Machine, fits, here) = interop/machine,
	shapes = (#Circle, #Square) = interop/shapes,
)

main = () {
	print(show((dotnet.sqrt(2.0), dotnet.max(3, 9), dotnet.pi())))
	print(dotnet.upper("interop"))
	letters = dotnet.split("b,ccc,a", ",")
	print(dotnet.join("+", dotnet.sorted(letters)))
	print(show((dotnet.longest(letters), letters)))
	b = dotnet.builder()
	_ = dotnet.append(dotnet.append(b, "Hello, "), ".NET")
	print(dotnet.contents(b))
	dotnet.dispose(dotnet.disposable(() { print("disposed") }))

	print(show((callbacks.quadruple(10), callbacks.sum(arrays.of(1, 2, 3)), callbacks.clamped(50))))
	print(callbacks.shout(callbacks.greet("i")))
	callbacks.repeat(2, (i) { print("callback " <> show(i)) })
	print(callbacks.page)
	print(show(callbacks.pick()))
	print(callbacks.log() <- (#Clock(now = () { 9 })))

	print(show((shapes.area(#Square(side = 1.5)), shapes.scaled(#Circle(radius = 1.0), 2.0))))
	print(show((shapes.measure("2.5 cm"), shapes.measure("cm"), shapes.largest(arrays.of(1.0, 3.0)))))

	machine = here()
	print(show((machine.has_directory("."), fits(1) <- (machine))))
	print(show(fits(100) <- (#Machine(processors = () { 8 }, has_directory = (_) { #False() }))))
}
