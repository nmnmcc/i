// SPDX-License-Identifier: GPL-3.0-or-later

// Uses a type and a function of another package.

(
	(#Square, area) = geometry/shapes,
)

main = () {
	square = #Square(side = 2.0)
	print(show(area(square) * 3.0))
	print(show(square))
}
