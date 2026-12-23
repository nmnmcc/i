// SPDX-License-Identifier: GPL-3.0-or-later

// Random points, for surfaces that scatter light.

(
	(#Vec, dot) = raytracer/vectors,
)

(
	random_in_ball,
)

// A point in the unit ball: points of the surrounding cube are tried until one is inside.
random_in_ball = () {
	point = #Vec(2.0 * random.float() - 1.0, 2.0 * random.float() - 1.0, 2.0 * random.float() - 1.0)
	@if(dot(point, point) <= 1.0, point, random_in_ball())
}
