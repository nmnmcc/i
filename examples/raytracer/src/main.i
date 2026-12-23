// SPDX-License-Identifier: GPL-3.0-or-later

// The same seed gives the same picture.

(raytracer/picture)

main = () {
	states.run(random.seed(1), () <- (generator : #State(#Random)) { picture.render() }).0
}
