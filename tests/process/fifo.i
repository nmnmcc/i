// SPDX-License-Identifier: GPL-3.0-or-later

(
	std/concurrency/queues,
)

main = () {
	queue = queues.unbounded[Int]()
	// Each takes a value, one after the other, before the last one offers them.
	taken = tasks.map(arrays.range(0, 5), (k : Int) {
		time.sleep(time.milliseconds(100 * k))
		k == 4
		|> (#False()) { queue.take() |> (#Some(n)) { n } & (#None()) { 0 } }
		 & (#True()) {
			arrays.each(arrays.range(1, 5), queue.offer)
			0
		 }
	}, 5)
	print(show(taken))
}
