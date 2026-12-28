// SPDX-License-Identifier: GPL-3.0-or-later

// A camera that looks at the world, one character for each cell of the picture.

(
	(#Bounce, #Hit, #Ray) = raytracer/scene,
	(#Vec) = raytracer/vectors,
)

(
	render,
)

// width is the number of characters in a line of the picture.
width = 72

// height is the number of lines of the picture.
height = 18

// samples is the number of rays for each character.
samples = 32

// shades holds the characters from the darkest to the brightest, for dark text on a light background.
shades = "@%#*+=-:. "

// max_bounces is how often a ray bounces before its light is lost.
max_bounces = 6

// render prints the picture, one line at a time.
render = () -> () {
	arrays.each(arrays.range(0, height), (row) {
		print(strings.concat(arrays.init(width, (column) { cell(column, row) })))
	})
}

// trace returns the light that comes back along 'ray', from 0.0 to 1.0, after at most 'bounces' bounces.
trace = (ray : #Ray, bounces : Int) -> Float {
	hits = arrays.choose(scene.world, (sphere) { scene.intersect(sphere, ray) })
	arrays.min_by(hits, (hit : #Hit) { hit.distance })
	// A ray that hits nothing reaches the white sky, the only source of light.
	|> (#None()) { 1.0 }
	 & (#Some(hit)) {
		@if(bounces == 0, 0.0, {
			scene.scatter(hit.material, ray, hit)
			|> (#None()) { 0.0 }
			 & (#Some(#Bounce(albedo, ray = next))) { albedo * trace(next, bounces - 1) }
		})
	 }
}

// cell returns the character of one cell of the picture: the average over random points of the cell.
cell = (column : Int, row : Int) -> String {
	light = arrays.init(samples, (_) {
		u = { to_float(column) + random.float() } / to_float(width)
		v = { to_float(row) + random.float() } / to_float(height)
		// A character is about twice as high as it is wide. The camera looks slightly down.
		direction = #Vec({ u - 0.5 } * to_float(width) / to_float(height), { 0.4 - v } * 2.0, -1.4)
		trace(#Ray(origin = #Vec(0.0, 0.0, 0.0), direction = direction), bounces = max_bounces)
	})
	// The square root corrects for gamma.
	brightness = math.sqrt(arrays.sum_float(light) / to_float(samples))
	strings.at(shades, to_int(brightness * to_float(strings.length(shades) - 1) + 0.5))
}
