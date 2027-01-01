// SPDX-License-Identifier: GPL-3.0-or-later

main = () { stuck() }

stuck = () { clock.virtual(0, wait_for_value) }

wait_for_value = () {
	queue = queues.unbounded[Int]()
	_ = ensure(() { queue.take() }, () {
		print("cleaning up")
		_ = queue.take()
		()
	})
	print("not reached")
}
