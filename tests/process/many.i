// SPDX-License-Identifier: GPL-3.0-or-later

(
	std/concurrency/queues,
)

main = () {
	queue = queues.unbounded[Int]()
	(taken, _) = tasks.both(
		() { tasks.replicate(100000, () { queue.take() |> (#Some(n)) { n } & (#None()) { 0 } }) },
		() { arrays.each(arrays.range(0, 100000), queue.offer) },
	)
	print(show(arrays.sum(taken)))
}
