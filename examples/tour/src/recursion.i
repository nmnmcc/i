// SPDX-License-Identifier: GPL-3.0-or-later

// Recursion is the only loop. A call in tail position uses no stack.

(
	sum,
	is_even,
)

// sum returns 'total' plus the whole numbers from 1 to 'n', which is not negative.
sum : (n : Int, total : Int) -> Int =
	  (0, total) { total }
	& (n, total) { sum(n - 1, total + n) }

// is_even reports whether 'n', which is not negative, is even.
is_even : (n : Int) -> Bool = (0) { #True() } & (n) { is_odd(n - 1) }

// is_odd reports whether 'n', which is not negative, is odd.
is_odd : (n : Int) -> Bool = (0) { #False() } & (n) { is_even(n - 1) }
