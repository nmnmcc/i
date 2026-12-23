// SPDX-License-Identifier: GPL-3.0-or-later

// Invokes the macros of the control module.

(
	(power, twice, unless) = macros/control,
)

main = () {
	@unless(1 > 2, print("1 is not greater than 2"))
	value = 20
	print(show(@twice(value + 1)))
	print(show(@power(3, 4)))
}
