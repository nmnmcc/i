// SPDX-License-Identifier: GPL-3.0-or-later

// Draws three spheres on a plane in ASCII. The same seed gives the same picture.

(
	raytracer/picture,
)

main = () {
	random.seeded(1, picture.render)
}
