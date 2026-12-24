// SPDX-License-Identifier: GPL-3.0-or-later

(
	#Square(..),
	area,
)

#Square = (side = Float)

area = (#Square(side = s)) { s * s }
