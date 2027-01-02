// SPDX-License-Identifier: GPL-3.0-or-later

// Makes 100,000 numbers into strings and sorts these, 10 times.

main = () {
	print(show(arrays.fold(arrays.range(0, 10), 0, (total, _) {
		sorted = arrays.sort(arrays.init(100000, (i) { show(i * 7919 % 100003) }))
		total + strings.length(arrays.at(sorted, 500))
	})))
}
