// SPDX-License-Identifier: GPL-3.0-or-later

// Shapes. Other packages can construct a square, and match one with a pattern.

(
	area,
	#Square(..),
)

#Square = (side = Float)

area = (#Square(side = s)) { s * s }
