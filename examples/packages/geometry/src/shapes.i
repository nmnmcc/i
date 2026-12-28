// SPDX-License-Identifier: GPL-3.0-or-later

// Shapes and their areas. Other packages use this module: it exports the shapes of the modules in the directory of the
// same name, and leaves out what only this package needs, such as the area of each kind.
//
//     shapes.area(shapes.#Circle(radius = 1.0))

(
	(#Circle) = geometry/shapes/circle,
	(#Square) = geometry/shapes/square,
)

(
	#Circle(..),
	#Square(..),
	Shape,
	area,
)

// Shape is a shape that 'area' can measure.
Shape = #Circle | #Square

// area returns the area of a shape.
area : (Shape) -> Float =
	  (shape : #Circle) { circle.area(shape) }
	& (shape : #Square) { square.area(shape) }
