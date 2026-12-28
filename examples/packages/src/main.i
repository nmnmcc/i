// SPDX-License-Identifier: GPL-3.0-or-later

// Uses the types and functions of another package.

(
	(#Circle, #Square, Shape) = geometry/shapes,
)

// largest returns the shape with the largest area, if there is one.
largest = (items : Array[Shape]) -> Option[Shape] { arrays.max_by(items, shapes.area) }

main = () {
	square = #Square(side = 2.0)
	print(show(square) <> " has the area " <> show(shapes.area(square)))
	print("The largest is " <> show(largest(arrays.of(square, #Circle(radius = 1.0)))))
}
