// SPDX-License-Identifier: GPL-3.0-or-later

// Sets, and functions with one branch for each kind of it.

(
	#Circle(..),
	#Rectangle(..),
	Shape,
	area,
)

#Circle = (radius = Float)
#Rectangle = (width = Float, height = Float)
Shape = #Circle | #Rectangle

// The compiler checks that no kind of shape is missing.
area = (#Circle(radius = r)) { 3.14159 * r * r } & (#Rectangle(width = w, height = h)) { w * h }
