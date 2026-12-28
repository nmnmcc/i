// SPDX-License-Identifier: GPL-3.0-or-later

// Random points, for surfaces that scatter light.

(
	(#Vec) = raytracer/vectors,
)

(
	random_in_ball,
)

// random_in_ball returns a random point of the ball of radius 1 around the origin.
random_in_ball = () -> #Vec {
	// Points of the surrounding cube are tried until one is inside.
	point = #Vec(2.0 * random.float() - 1.0, 2.0 * random.float() - 1.0, 2.0 * random.float() - 1.0)
	@if(vectors.dot(point, point) <= 1.0, point, random_in_ball())
}
