// SPDX-License-Identifier: GPL-3.0-or-later

// Queues: the order of values and of tasks that wait, limits, closing, cancellation, and 'select', which offers or takes
// at most once, whatever the others do.

or_zero = (value : Option[Int]) -> Int { value |> (#Some(n)) { n } & (#None()) { 0 } }

// A bounded queue lets 'offer' wait, and its values and those that wait keep their order.
bounds = () {
	queue = queues.bounded[Int](2)
	seen = tasks.both(
		() {
			arrays.each(arrays.range(0, 6), queue.offer)
			queue.close()
		},
		() { queues.drain(queue) },
	)
	print("in order: " <> show(seen.1))
	print("closed: " <> show(queue.take()))
}

// Ten tasks offer and ten take, and every value arrives once.
shared = () {
	queue = queues.bounded[Int](8)
	(_, sums) = tasks.both(
		() {
			_ = tasks.map(arrays.range(0, 10), (part : Int) {
				arrays.each(arrays.range(part * 1000, part * 1000 + 1000), queue.offer)
			})
			queue.close()
		},
		() { tasks.map(arrays.range(0, 10), (_ : Int) { arrays.sum(queues.drain(queue)) }) },
	)
	print("shared: " <> show(arrays.sum(sums)))
}

// A task that is cancelled while it waits takes nothing.
cancelled = () {
	queue = queues.unbounded[Int]()
	print("gave up: " <> show(tasks.timeout(time.milliseconds(10), queue.take)))
	queue.offer(1)
	print("still there: " <> show(queue.take()))
}

// The first queue that has a value counts, and the others keep theirs.
chosen = () {
	numbers = queues.unbounded[Int]()
	full = queues.bounded[Int](1)
	full.offer(1)
	numbers.offer(7)
	print("chosen: " <> queues.select(arrays.of(
		() { "took " <> show(or_zero(numbers.take())) },
		() {
			full.offer(2)
			"offered"
		},
		() {
			clock.sleep(60000)
			"waited"
		},
	)))
	full.close()
	print("the other: " <> show(queues.drain(full)))
	print("nothing came: " <> queues.select(arrays.of(
		() { "took " <> show(or_zero(numbers.take())) },
		() {
			clock.sleep(5)
			"waited"
		},
	)))
	print("closed: " <> queues.select(arrays.of(
		() { "took " <> show(numbers.take()) },
		() { "took " <> show(full.take()) },
	)))
}

// What follows the first step of the chosen option is not disturbed, and can use queues as well.
after = () {
	jobs = queues.unbounded[Int]()
	results = queues.unbounded[Int]()
	arrays.each(arrays.range(1, 4), jobs.offer)
	total = queues.select(arrays.of(
		() {
			first = or_zero(jobs.take())
			second = or_zero(jobs.take())
			third = or_zero(jobs.take())
			results.offer(first + second + third)
			or_zero(results.take())
		},
		() { or_zero(results.take()) },
	))
	print("after the choice: " <> show(total))
}

// An option that was not chosen cleans up, which can use a queue.
cleanup = () {
	first = queues.unbounded[Int]()
	second = queues.unbounded[Int]()
	log = queues.unbounded[String]()
	first.offer(1)
	_ = queues.select(arrays.of(
		() { first.take() },
		() { ensure(() { second.take() }, () { log.offer("cleaned up") }) },
	))
	log.close()
	print("cleanups: " <> show(arrays.length(queues.drain(log)) < 2))
}

// Of two queues that always have a value, neither is forgotten.
fair = () {
	first = queues.unbounded[Int]()
	second = queues.unbounded[Int]()
	arrays.each(arrays.range(0, 1000), (_ : Int) {
		first.offer(0)
		second.offer(1)
	})
	taken = arrays.sum(arrays.map(arrays.range(0, 1000), (_ : Int) {
		queues.select(arrays.of(() { or_zero(first.take()) }, () { or_zero(second.take()) }))
	}))
	print("fair: " <> show(taken > 350 && taken < 650))
}

// Options that fail, and values that arrive at the same time: each value is taken once or is still in the queue.
kept = () {
	values = queues.unbounded[Int]()
	(_, taken) = tasks.both(
		() {
			arrays.each(arrays.range(0, 20000), values.offer)
			values.close()
		},
		() {
			arrays.sum(tasks.map(arrays.range(0, 20000), (_ : Int) -> Int {
				catch(() {
					queues.select(arrays.of(
						() { values.take() |> (#Some(_)) { 1 } & (#None()) { 0 } },
						() -> Int {
							clock.sleep(0)
							raise("failed")
						},
					))
				}) |> (#Ok(n)) { n } & (#Error(_)) { 0 }
			}))
		},
	)
	print("lost: " <> show(20000 - taken - arrays.length(queues.drain(values))))
}

main = () {
	bounds()
	shared()
	cancelled()
	chosen()
	after()
	cleanup()
	fair()
	kept()
}
