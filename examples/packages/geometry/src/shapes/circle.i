// SPDX-License-Identifier: GPL-3.0-or-later

(
	#Circle(..),
	area,
)

#Circle = (radius = Float)

area = (#Circle(radius = r)) { math.pi * r * r }
