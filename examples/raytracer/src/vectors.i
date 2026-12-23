// SPDX-License-Identifier: GPL-3.0-or-later

// Vectors in three dimensions.

(
	#Vec(..),
	add,
	sub,
	scale,
	dot,
	unit,
	reflect,
)

#Vec = (Float, Float, Float)

add = (#Vec(a, b, c), #Vec(x, y, z)) { #Vec(a + x, b + y, c + z) }
sub = (#Vec(a, b, c), #Vec(x, y, z)) { #Vec(a - x, b - y, c - z) }
scale = (#Vec(x, y, z), k : Float) { #Vec(x * k, y * k, z * k) }
dot = (#Vec(a, b, c), #Vec(x, y, z)) { a * x + b * y + c * z }
unit = (v : #Vec) { scale(v, 1.0 / math.sqrt(dot(v, v))) }
reflect = (v : #Vec, normal : #Vec) { sub(v, scale(normal, 2.0 * dot(v, normal))) }
