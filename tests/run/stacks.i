// SPDX-License-Identifier: GPL-3.0-or-later

// A task keeps its numbers while other stacks run, and a stack serves another task after one that has ended, also after
// a deep recursion.

(
	std/concurrency/tasks,
	std/core,
	(#Clock) = std/system/clock,
)

deep = (n : Int) -> Int { @if(n == 0, 0, 1 + deep(n - 1)) }

work = (n : Int) <- (clock : #Clock) -> Float {
	a = core.to_float(n)
	b = a * 2.0
	c = a / 4.0
	arrays.each(arrays.range(0, 5), (_) { clock.sleep(1) })
	depth = @if(n % 50 == 0, deep(5000), 5000)
	a + b + c + core.to_float(depth)
}

round = () <- (_ : #Clock) -> Float { arrays.fold(tasks.map(arrays.range(0, 300), work, concurrency = 300), 0.0, (sum, x) { sum + x }) }

main = () { arrays.each(arrays.range(0, 4), (_) { print(show(round())) }) }
