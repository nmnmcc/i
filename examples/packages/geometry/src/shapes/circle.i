// SPDX-License-Identifier: GPL-3.0-or-later

// Circles, a part of 'geometry/shapes'. Not for other packages: import 'geometry/shapes'.

(
	#Circle(..),
	area,
)

// A #Circle is a circle of a radius.
#Circle = (radius = Float)

// area returns the area of a circle.
area = (#Circle(radius)) -> Float { math.pi * radius * radius }
