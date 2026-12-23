// Data and functions. A function can have several branches.
#Circle = (radius = Float)
#Rectangle = (width = Float, height = Float)
Shape = #Circle | #Rectangle

area = (#Circle(radius = r)) { 3.14159 * r * r } & (#Rectangle(width = w, height = h)) { w * h }

// Recursion is the only loop. Tail calls use no stack.
sum = (0, total : Int) { total } & (n : Int, total : Int) { sum(n - 1, total + n) }

even = (0) { #True() } & (n : Int) { odd(n - 1) }
odd = (0) { #False() } & (n : Int) { even(n - 1) }

// A function asks its caller for what it needs.
#Clock = (now = () -> Int)
stamp = (message : String) <- (clock : #Clock) { show(clock.now()) <> " " <> message }

// Failure is a service too.
half = (n : Int) { n % 2 == 0 |> (#True()) { n / 2 } & (#False()) { raise("odd number: " <> show(n)) } }

main = () {
	print(show(area(#Circle(radius = 1.0))))
	print(show(area(#Rectangle(width = 2.0, height = 3.5))))
	print(show(sum(10000000, 0)))
	print(show(even(1000001)))
	print(stamp("started") <- (#Clock(now = () { 42 })))
	print(show(catch(() { half(10) })))
	print(show(catch(() { half(7) })))
	squares = arrays.map(arrays.range(0, 6), (n) { n * n })
	print(show(squares))
	print(show(arrays.fold(squares, 0, (a, b) { a + b })))
	print(show(arrays.get(squares, 10)))
}
