// SPDX-License-Identifier: GPL-3.0-or-later

// Shapes. This module is what other packages use. It exports the shapes from the modules in the directory of the same
// name, and leaves out what only this package needs, such as the area of each kind.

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

Shape = #Circle | #Square

area = (shape : #Circle) { circle.area(shape) } & (shape : #Square) { square.area(shape) }
