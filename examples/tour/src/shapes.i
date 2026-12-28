// SPDX-License-Identifier: GPL-3.0-or-later

// Sets, and functions with one branch for each kind of them.

(
	#Circle(..),
	#Rectangle(..),
	Shape,
	area,
)

#Circle = (radius = Float)
#Rectangle = (width = Float, height = Float)

// Shape is a shape that 'area' can measure.
Shape = #Circle | #Rectangle

// area returns the area of a shape. The compiler checks that no kind of shape is missing.
area : (Shape) -> Float =
	  (#Circle(radius)) { 3.14159 * radius * radius }
	& (#Rectangle(width, height)) { width * height }
