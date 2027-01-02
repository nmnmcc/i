// SPDX-License-Identifier: GPL-3.0-or-later

// Adds 400,000 keys to a map and reads each of them.

key = (i : Int) -> Int { i * 7919 % 1000003 }

main = () {
	map = arrays.fold(arrays.range(0, 400000), maps.empty[Int, Int](), (map, i) { maps.insert(map, key(i), i) })
	print(show(arrays.fold(arrays.range(0, 400000), 0, (sum, i) { sum + maps.get_or(map, key(i), 0) })))
}
