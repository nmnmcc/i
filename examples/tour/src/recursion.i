// SPDX-License-Identifier: GPL-3.0-or-later

// Recursion is the only loop. A call in tail position uses no stack.

(
	sum,
	even,
)

sum = (0, total : Int) { total } & (n : Int, total : Int) { sum(n - 1, total + n) }

even = (0) { #True() } & (n : Int) { odd(n - 1) }
odd = (0) { #False() } & (n : Int) { even(n - 1) }
