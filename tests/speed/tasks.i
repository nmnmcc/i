// SPDX-License-Identifier: GPL-3.0-or-later

// Starts 10,000 tasks that do nothing and waits for them, 100 times.

(
	std/concurrency/tasks,
)

main = () {
	print(show(arrays.fold(arrays.range(0, 100), 0, (sum, _) {
		sum + arrays.length(tasks.map(arrays.range(0, 10000), (n) { n }, concurrency = 10000))
	})))
}
