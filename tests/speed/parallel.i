// SPDX-License-Identifier: GPL-3.0-or-later

// Eight tasks compute a Fibonacci number each.

(
	std/concurrency/tasks,
)

fib = (n : Int) -> Int { @if(n < 2, n, fib(n - 1) + fib(n - 2)) }

main = () { print(show(arrays.sum(tasks.map(arrays.range(0, 8), (_) { fib(35) }, concurrency = 8)))) }
