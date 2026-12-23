// SPDX-License-Identifier: GPL-3.0-or-later

// A camera that looks at the world, one character for each cell of the picture.

(
	(#Vec) = raytracer/vectors,
	(uniform) = raytracer/chance,
	(#Ray, #Hit, world, intersect, scatter) = raytracer/scene,
)

(render)

width = 72
height = 18
samples = 32

// From the darkest to the brightest, for dark text on a light background.
shades = "@%#*+=-:. "

// The light that comes back along a ray, from 0.0 to 1.0.
trace = (ray : #Ray, bounces : Int) -> Float {
	hits = arrays.choose(world, (sphere) { intersect(sphere, ray) })
	arrays.min_by(hits, (hit : #Hit) { hit.distance })
	|> (#None()) { 1.0 } // the white sky, the only source of light
	& (#Some(hit)) {
		@if(bounces == 0, 0.0, {
			scatter(hit.material, ray, hit)
			|> (#None()) { 0.0 }
			& (#Some((albedo, next))) { albedo * trace(next, bounces - 1) }
		})
	}
}

// The character for one cell of the picture: the average over random points of the cell.
cell = (column : Int, row : Int) {
	light = arrays.init(samples, (_) {
		u = { to_float(column) + uniform() } / to_float(width)
		v = { to_float(row) + uniform() } / to_float(height)
		// A character is about twice as high as it is wide. The camera looks slightly down.
		direction = #Vec({ u - 0.5 } * to_float(width) / to_float(height), { 0.4 - v } * 2.0, -1.4)
		trace(#Ray(origin = #Vec(0.0, 0.0, 0.0), direction = direction), 6)
	})
	// The square root corrects for gamma.
	brightness = math.sqrt(arrays.sum_float(light) / to_float(samples))
	strings.at(shades, to_int(brightness * to_float(strings.length(shades) - 1) + 0.5))
}

render = () {
	arrays.each(arrays.range(0, height), (row) {
		print(strings.concat(arrays.init(width, (column) { cell(column, row) })))
	})
}
