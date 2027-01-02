// SPDX-License-Identifier: GPL-3.0-or-later

// Passes 1,000,000 values to another task and back, one at a time.

(
	std/concurrency/queues,
	std/concurrency/tasks,
)

count = 1000000

main = () {
	there = queues.bounded[Int](1)
	back = queues.bounded[Int](1)
	(sum, _) = tasks.both(() {
		arrays.fold(arrays.range(0, count), 0, (sum, i) {
			there.offer(i)
			sum + options.default_value(back.take(), 0)
		})
	}, () {
		arrays.each(arrays.range(0, count), (_) { options.each(there.take(), back.offer) })
	})
	print(show(sum))
}
