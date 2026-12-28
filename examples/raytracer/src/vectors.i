// SPDX-License-Identifier: GPL-3.0-or-later

// Vectors in three dimensions.

(
	#Vec(..),
	add,
	subtract,
	scale,
	dot,
	unit,
	reflect,
)

// #Vec is a vector, or a point, by its coordinates x, y, and z.
#Vec = (Float, Float, Float)

// add returns the sum of two vectors.
add = (#Vec(x1, y1, z1), #Vec(x2, y2, z2)) -> #Vec { #Vec(x1 + x2, y1 + y2, z1 + z2) }

// subtract returns the first vector minus the second.
subtract = (#Vec(x1, y1, z1), #Vec(x2, y2, z2)) -> #Vec { #Vec(x1 - x2, y1 - y2, z1 - z2) }

// scale returns the vector with each coordinate multiplied by 'factor'.
scale = (#Vec(x, y, z), factor : Float) -> #Vec { #Vec(x * factor, y * factor, z * factor) }

// dot returns the dot product of two vectors.
dot = (#Vec(x1, y1, z1), #Vec(x2, y2, z2)) -> Float { x1 * x2 + y1 * y2 + z1 * z2 }

// unit returns the vector of length 1 in the direction of 'vector', whose length is not 0.
unit = (vector : #Vec) -> #Vec { scale(vector, 1.0 / math.sqrt(dot(vector, vector))) }

// reflect returns 'vector' mirrored by the surface whose normal, of length 1, is 'normal'.
reflect = (vector : #Vec, normal : #Vec) -> #Vec { subtract(vector, scale(normal, 2.0 * dot(vector, normal))) }
