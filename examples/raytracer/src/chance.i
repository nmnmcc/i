// SPDX-License-Identifier: GPL-3.0-or-later

// Random numbers. The generator is a service, so it is not a parameter of every function.

((#Vec, dot) = raytracer/vectors)

(uniform, random_in_ball)

// A number from 0.0 up to 1.0. The caller provides the generator.
uniform = () <- (generator : #State(#Random)) {
	(value, after) = random.float(generator.get())
	generator.put(after)
	value
}

// A point in the unit ball: points of the surrounding cube are tried until one is inside.
random_in_ball = () {
	point = #Vec(2.0 * uniform() - 1.0, 2.0 * uniform() - 1.0, 2.0 * uniform() - 1.0)
	@if(dot(point, point) <= 1.0, point, random_in_ball())
}
