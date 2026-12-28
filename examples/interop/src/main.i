// SPDX-License-Identifier: GPL-3.0-or-later

// Calls what the other modules export, which reaches .NET through C# and F#.

(
	(#Counter) = interop/callbacks,
	interop/dotnet,
	(#Machine) = interop/machines,
	(#Circle, #Square) = interop/shapes,
)

main = () {
	print(show((dotnet.sqrt(2.0), dotnet.max(3, 9), dotnet.pi())))
	print(dotnet.to_upper("interop"))
	letters = dotnet.split("b,ccc,a", ",")
	print(dotnet.join(dotnet.sort(letters), "+"))
	print(show((dotnet.longest(letters), dotnet.longest(arrays.of()), letters)))
	builder = dotnet.builder()
	_ = dotnet.append(dotnet.append(builder, "Hello, "), ".NET")
	print(dotnet.contents(builder))
	dotnet.dispose(dotnet.disposable(() { print("disposed") }))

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
