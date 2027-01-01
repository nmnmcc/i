// SPDX-License-Identifier: GPL-3.0-or-later

(
	std/data/strings,
)

main = () {
	line = strings.join(arrays.repeat("x", 2000), "")
	_ = tasks.replicate(300, () { print(line) })
	()
}
