// SPDX-License-Identifier: GPL-3.0-or-later

// Five tasks put 200,000 values each into one queue, and five others take them out.

(
	std/concurrency/queues,
	std/concurrency/tasks,
)

count = 200000

main = () {
	queue = queues.bounded[Int](1000)
	sums = tasks.map(arrays.range(0, 10), (k) {
		arrays.fold(arrays.range(0, count), 0, (sum, i) {
			@if(k < 5, {
				queue.offer(i)
				sum
			}, sum + options.default_value(queue.take(), 0))
		})
	}, concurrency = 10)
	print(show(arrays.sum(sums)))
}
