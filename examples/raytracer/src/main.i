// SPDX-License-Identifier: GPL-3.0-or-later

// The same seed gives the same picture.

(
	raytracer/picture,
)

main = () {
	random.seeded(1, () { picture.render() })
}
