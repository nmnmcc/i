// SPDX-License-Identifier: GPL-3.0-or-later

// Squares, a part of 'geometry/shapes'. Not for other packages: import 'geometry/shapes'.

(
	#Square(..),
	area,
)

// A #Square is a square, whose sides have one length.
#Square = (side = Float)

// area returns the area of a square.
area = (#Square(side)) -> Float { side * side }
