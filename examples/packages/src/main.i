// SPDX-License-Identifier: GPL-3.0-or-later

// Uses types and a function of another package.

(
	(#Circle, #Square, Shape, area) = geometry/shapes,
)

largest = (shapes : Array[Shape]) -> Option[Shape] { arrays.max_by(shapes, area) }

main = () {
	square = #Square(side = 2.0)
	print(show(square) <> " has the area " <> show(area(square)))
	print("The largest is " <> show(largest(arrays.of(square, #Circle(radius = 1.0)))))
}
