// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/pools,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(if, show) = std/core,
	(catch, raise) = std/failures,
	(#None) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	std/system/time,
	std/testing,
)

(
	one_that_is_free_is_used_again,
	no_more_than_the_size_are_made,
	who_waits_too_long_is_told,
	each_waits_as_long_as_the_others,
	a_clock_that_fails_fails_who_waits,
	one_that_does_not_work_is_replaced,
	what_checks_one_can_need_services,
	one_that_cannot_be_made_is_a_failure,
	all_are_closed_at_the_end,
	a_failure_gives_back_what_it_used,
	a_task_that_is_cancelled_gives_back_what_it_used,
	a_cancelled_borrower_keeps_no_permit,
	nothing_is_lent_after_the_end,
	a_pool_of_nothing_is_a_mistake,
)

// Runs 'body' with what makes the numbers 1, 2, 3, ... and what notes that one was closed. Returns the numbers that
// were closed, and how many were made.
numbered = [N](body : (open : () -> Int, close : (Int) -> ()) <- (..N) -> ()) -> (closed = Array[Int], made = Int) {
	states.cell(0, (made, _, change) {
		states.cell(arrays.of[Int](), (closed, _, note) {
			body(
				() { change((count) { count + 1 }) },
				(item) {
					_ = note((items) { arrays.append(items, arrays.of(item)) })
					()
				},
			)
			(closed = closed(), made = made())
		})
	})
}

one_that_is_free_is_used_again = () {
	seen = numbered((open, close) {
		pools.run(open, close, (pool) {
			testing.equal((pool.use((item) { item }), pool.use((item) { item })), (1, 1))
			// Two at once are two.
			testing.equal(pool.use((first) { pool.use((second) { (first, second) }) }), (1, 2))
			// The one that was used last is used first.
			testing.equal(pool.use((item) { item }), 1)
		})
	})
	testing.equal((arrays.sort(seen.closed), seen.made), (arrays.of(1, 2), 2))
}

no_more_than_the_size_are_made = () {
	seen = numbered((open, close) {
		pools.run(open, close, (pool) {
			used = tasks.map(arrays.range(0, 200), (_) {
				pool.use((item) {
					time.sleep(time.milliseconds(1))
					item
				})
			}, concurrency = 50)
			testing.equal(arrays.sort(arrays.distinct(used)), arrays.of(1, 2, 3))
		}, size = 3)
	})
	testing.equal((arrays.length(seen.closed), seen.made), (3, 3))
}

who_waits_too_long_is_told = () {
	pools.run(() { 1 }, (_) { () }, (pool) {
		pool.use((_) {
			testing.equal(testing.raises(() { pool.use((_) { () }) }), pools.#Full())
		})
		pool.use((_) { () })
	}, size = 1, patience = time.milliseconds(10))
}

each_waits_as_long_as_the_others = () {
	pools.run(() { 1 }, (_) { () }, (pool) {
		answers = tasks.map(arrays.of(0, 1, 4, 8, 30), (after : Int) <- (clock : #Clock) {
			clock.sleep(after)
			came = clock.ticks()
			catch(() { pool.use((_) { clock.sleep(@if(after == 0, 13, 1)) }) })
			|> (#Ok(_)) { "used" }
			 & (#Error(pools.#Full())) { "refused after " <> show(clock.ticks() - came) }
		}, concurrency = 5)
		// The one of 4 has its turn at 13, and that of 8 at 14.
		testing.equal(answers, arrays.of("used", "refused after 10", "used", "used", "used"))
	}, size = 1, patience = time.milliseconds(10))
}

a_clock_that_fails_fails_who_waits = () <- (clock : #Clock) {
	stopped = #Clock(..clock, sleep = (_ : Int) { panic("pools_test.stopped: the clock has stopped.") })
	pools.run(() { 1 }, (_) { () }, (pool) {
		pool.use((_) {
			message = testing.panics(() { catch(() { pool.use((_) { () }) }) })
			testing.equal(message, "pools_test.stopped: the clock has stopped.")
		})
		pool.use((_) { () })
	}, size = 1) <- (stopped)
}

one_that_does_not_work_is_replaced = () <- (clock : #Clock) {
	seen = numbered((open, close) {
		pools.run(open, close, (pool) {
			after = (idle : Int) {
				clock.sleep(idle)
				pool.use((item) { item })
			}
			testing.equal(arrays.map(arrays.of(0, 20, 19), after), arrays.of(1, 2, 2))
		}, works = (_, idle) { idle < 20 })
	})
	testing.equal((seen.closed, seen.made), (arrays.of(1, 2), 2))
}

// Takes every one for working, and counts how often it is asked.
counted = (_ : Int, _ : Int) <- (checks : states.#State[Int]) -> Bool {
	_ = checks.update((before) { before + 1 })
	#True()
}

what_checks_one_can_need_services = () {
	(_, checks) = states.run(0, () {
		pools.run(() { 1 }, (_) { () }, (pool) {
			_ = pool.use((item) { item })
			_ = pool.use((item) { item })
			()
		}, works = counted)
	})
	testing.equal(checks, 1)
}

one_that_cannot_be_made_is_a_failure = () {
	seen = numbered((open, close) {
		usually = () {
			item = open()
			@if(item == 1, raise("no luck"), item)
		}
		pools.run(usually, close, (pool) {
			testing.equal(testing.raises(() { pool.use((item) { item }) }), "no luck")
			// The place is free again.
			testing.equal(pool.use((item) { item }), 2)
		}, size = 1)
	})
	testing.equal(seen.closed, arrays.of(2))
}

all_are_closed_at_the_end = () {
	seen = numbered((open, close) {
		problem = testing.raises(() {
			pools.run(open, close, (pool) {
				_ = pool.use((item) { item })
				raise("enough")
			})
		})
		testing.equal(problem, "enough")
	})
	testing.equal(seen.closed, arrays.of(1))
}

a_failure_gives_back_what_it_used = () {
	pools.run(() { 1 }, (_) { () }, (pool) {
		testing.equal(testing.raises(() { pool.use((_) { raise("oh") }) }), "oh")
		testing.equal(pool.use((item) { item }), 1)
	}, size = 1, patience = time.milliseconds(10))
}

a_task_that_is_cancelled_gives_back_what_it_used = () {
	pools.run(() { 1 }, (_) { () }, (pool) {
		late = () { pool.use((_) { time.sleep(time.hours(1)) }) }
		testing.equal(tasks.timeout(time.milliseconds(5), late), #None())
		// So does one that waits for its turn.
		pool.use((_) { testing.equal(tasks.timeout(time.milliseconds(5), late), #None()) })
		testing.equal(pool.use((item) { item }), 1)
	}, size = 1)
}

a_cancelled_borrower_keeps_no_permit = () {
	pools.run(() { 1 }, (_) { () }, (pool) {
		scopes.run(() {
			begun = queues.unbounded[()]()
			borrower = tasks.start(() {
				begun.offer(())
				pool.use((_) { () })
			})
			_ = begun.take()
			// Cancel after the permit is taken, before the borrower uses it.
			_ = tasks.start(() { borrower.cancel() })
			_ = borrower.await()
			()
		})
		testing.equal(pool.use((item) { item }), 1)
	}, size = 1, patience = time.milliseconds(50))
}

nothing_is_lent_after_the_end = () {
	kept = pools.run(() { 1 }, (_) { () }, (pool) { pool })
	testing.equal(
		testing.panics(() { kept.use((item) { item }) }),
		"pools.use: the function that was given to 'run' has returned, so the pool is closed.",
	)
}

a_pool_of_nothing_is_a_mistake = () {
	testing.equal(
		testing.panics(() { pools.run(() { 1 }, (_) { () }, (_) { () }, size = 0) }),
		"pools.run: 'size' must be greater than 0.",
	)
}
