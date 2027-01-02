// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/tasks,
	(show) = std/core,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	std/system/time,
	std/testing,
)

(
	values_keep_their_order,
	waiters_keep_their_turn,
	a_full_queue_lets_offer_wait,
	a_queue_can_forget_values,
	a_closed_queue_has_an_end,
	a_closed_queue_takes_nothing,
	tasks_share_a_queue,
	a_pipeline_has_several_stages,
	a_cancelled_task_takes_nothing,
	a_cancelled_task_loses_nothing,
	the_first_queue_with_a_value_is_chosen,
	what_follows_the_choice_is_not_disturbed,
	an_option_that_is_not_chosen_cleans_up,
	no_queue_is_forgotten,
	no_value_is_lost,
	a_queue_has_room_for_one_at_least,
	a_choice_of_nothing_is_a_mistake,
)

or_zero = (value : Option[Int]) -> Int { options.default_value(value, 0) }

values_keep_their_order = () {
	queue = queues.bounded[Int](2)
	(_, seen) = tasks.both(
		() {
			arrays.each(arrays.range(0, 100), queue.offer)
			queue.close()
		},
		() { queues.drain(queue) },
	)
	testing.equal(seen, arrays.range(0, 100))
}

waiters_keep_their_turn = () {
	// Freeing a slot or offering a value makes the oldest waiter ready.
	// A second operation in the task that woke it must leave it its turn.
	queue = queues.bounded[Int](2)
	(first, second) = tasks.both(queue.take, () {
		queue.offer(1)
		queue.offer(2)
		queue.take()
	})
	testing.equal((first, second), (#Some(1), #Some(2)))
	queue.offer(0)
	queue.offer(1)
	_ = tasks.both(() { queue.offer(2) }, () {
		_ = queue.take()
		_ = queue.take()
		queue.offer(3)
	})
	testing.equal((queue.take(), queue.take()), (#Some(2), #Some(3)))
}

a_full_queue_lets_offer_wait = () {
	queue = queues.bounded[Int](1)
	queue.offer(1)
	testing.equal(tasks.timeout(time.seconds(1), () { queue.offer(2) }), #None())
	// The value of an 'offer' that was cancelled does not arrive.
	testing.equal(queue.take(), #Some(1))
	queue.offer(3)
	testing.equal(queue.take(), #Some(3))
}

a_queue_can_forget_values = () {
	kept = (queue : queues.#Queue[Int]) {
		arrays.each(arrays.range(0, 5), queue.offer)
		first = queue.take()
		queue.offer(5)
		queue.close()
		(first, queues.drain(queue))
	}
	testing.equal(kept(queues.sliding[Int](3)), (#Some(2), arrays.of(3, 4, 5)))
	testing.equal(kept(queues.dropping[Int](3)), (#Some(0), arrays.of(1, 2, 5)))
}

a_closed_queue_has_an_end = () {
	queue = queues.unbounded[Int]()
	queue.offer(1)
	queue.close()
	testing.equal((queue.take(), queue.take(), queue.take()), (#Some(1), #None(), #None()))
}

a_closed_queue_takes_nothing = () {
	queue = queues.unbounded[Int]()
	queue.close()
	testing.equal(testing.panics(() { queue.offer(1) }), "queues.offer: a value was offered to a closed queue.")
}

// Ten tasks offer and ten take, and every value arrives once.
tasks_share_a_queue = () {
	queue = queues.bounded[Int](8)
	(_, taken) = tasks.both(
		() {
			_ = tasks.map(arrays.range(0, 10), (part : Int) {
				arrays.each(arrays.range(part * 1000, part * 1000 + 1000), queue.offer)
			})
			queue.close()
		},
		() { arrays.concat(tasks.replicate(10, () { queues.drain(queue) })) },
	)
	testing.equal(arrays.sort(taken), arrays.range(0, 10000))
}

a_pipeline_has_several_stages = () {
	jobs = queues.bounded[Int](8)
	squares = queues.unbounded[Int]()
	_ = tasks.all(arrays.of(
		() {
			arrays.each(arrays.range(0, 100), jobs.offer)
			jobs.close()
		},
		() {
			_ = tasks.replicate(4, () { queues.each(jobs, (n : Int) { squares.offer(n * n) }) })
			squares.close()
		},
	))
	testing.equal(arrays.sum(queues.drain(squares)), 328350)
}

a_cancelled_task_takes_nothing = () {
	queue = queues.unbounded[Int]()
	testing.equal(tasks.timeout(time.milliseconds(10), queue.take), #None())
	queue.offer(1)
	testing.equal(queue.take(), #Some(1))
}

// The others keep their values.
the_first_queue_with_a_value_is_chosen = () <- (clock : #Clock) {
	numbers = queues.unbounded[Int]()
	full = queues.bounded[Int](1)
	full.offer(1)
	numbers.offer(7)
	offered = () {
		full.offer(2)
		100
	}
	waited = () {
		clock.sleep(5)
		200
	}
	taken = () { or_zero(numbers.take()) }
	testing.equal(queues.select(arrays.of(taken, offered, waited)), 7)
	testing.equal(queues.select(arrays.of(taken, offered, waited)), 200)
	full.close()
	testing.equal(queues.drain(full), arrays.of(1))
	testing.equal(queues.select(arrays.of(numbers.take, full.take)), #None())
}

// The task is cancelled at any moment. It has taken the value and gives it back, or it has not taken it.
a_cancelled_task_loses_nothing = () {
	arrays.each(arrays.range(0, 2000), (_) {
		queue = queues.bounded[Int](1)
		queue.offer(1)
		scopes.run(() {
			taker = tasks.start(() {
				scopes.uncancellable(() {
					scopes.cancellable(queue.take) |> (#Some(value)) { queue.offer(value) } & (#None()) { () }
				})
			})
			_ = tasks.start(taker.cancel)
			_ = taker.await()
			()
		})
		queue.close()
		testing.equal(queues.drain(queue), arrays.of(1))
	})
}

// It can use queues as well.
what_follows_the_choice_is_not_disturbed = () {
	jobs = queues.unbounded[Int]()
	sums = queues.unbounded[Int]()
	arrays.each(arrays.range(1, 4), jobs.offer)
	total = queues.select(arrays.of(
		() {
			first = or_zero(jobs.take())
			second = or_zero(jobs.take())
			third = or_zero(jobs.take())
			sums.offer(first + second + third)
			or_zero(sums.take())
		},
		() { or_zero(sums.take()) },
	))
	testing.equal(total, 6)
}

an_option_that_is_not_chosen_cleans_up = () <- (clock : #Clock) {
	first = queues.unbounded[Int]()
	second = queues.unbounded[Int]()
	cleanups = queues.unbounded[String]()
	_ = tasks.both(
		() {
			clock.sleep(10)
			first.offer(1)
		},
		() {
			queues.select(arrays.of(
				first.take,
				() { scopes.ensure(second.take, () { cleanups.offer("cleaned up") }) },
			))
		},
	)
	cleanups.close()
	testing.equal(queues.drain(cleanups), arrays.of("cleaned up"))
}

// Both queues always have a value.
no_queue_is_forgotten = () {
	first = queues.unbounded[Int]()
	second = queues.unbounded[Int]()
	arrays.each(arrays.range(0, 1000), (_ : Int) {
		first.offer(0)
		second.offer(1)
	})
	taken = arrays.init(1000, (_ : Int) { or_zero(queues.select(arrays.of(first.take, second.take))) })
	seconds = arrays.sum(taken)
	testing.check(seconds > 350 && seconds < 650, "The second queue was chosen " <> show(seconds) <> " times of 1000.")
}

// Options fail at the time at which values arrive. Each value is taken once or is still in the queue.
no_value_is_lost = () <- (clock : #Clock) {
	values = queues.unbounded[Int]()
	(_, taken) = tasks.both(
		() {
			arrays.each(arrays.range(0, 20000), values.offer)
			values.close()
		},
		() {
			tasks.map(arrays.range(0, 20000), (_ : Int) -> Int {
				catch(() {
					queues.select(arrays.of(
						() { values.take() |> (#Some(_)) { 1 } & (#None()) { 0 } },
						() -> Int {
							clock.sleep(0)
							raise("failed")
						},
					))
				}) |> (#Ok(n)) { n } & (#Error(_)) { 0 }
			})
		},
	)
	testing.equal(arrays.sum(taken) + arrays.length(queues.drain(values)), 20000)
}

a_queue_has_room_for_one_at_least = () {
	testing.equal(testing.panics(() { queues.bounded[Int](0) }), "queues.bounded: 'capacity' must be greater than 0.")
	testing.equal(testing.panics(() { queues.sliding[Int](-1) }), "queues.sliding: 'capacity' must be greater than 0.")
	testing.equal(testing.panics(() { queues.dropping[Int](0) }), "queues.dropping: 'capacity' must be greater than 0.")
}

a_choice_of_nothing_is_a_mistake = () {
	none : Array[() -> Int] = arrays.of()
	testing.equal(testing.panics(() { queues.select(none) }), "queues.select: there is no choice.")
}
