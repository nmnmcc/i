// SPDX-License-Identifier: GPL-3.0-or-later

// Tasks, queues, schedules, and configuration. Tasks end in any order, so nothing is printed while they run.

(
	std/testing,
)

// A task that records that its cleanup ran.
waiting = (milliseconds : Int, value : String) <- (released : #State[Array[String]]) {
	() {
		ensure(
			() {
				clock.sleep(milliseconds)
				value
			},
			() {
				_ = released.update((names : Array[String]) -> Array[String] { arrays.append(names, arrays.of(value)) })
				()
			},
		)
	}
}

// Calls 'then' once the task of 'running' has started. A task that is cancelled before it starts acquires nothing, so
// it releases nothing, and how soon it starts depends on the computer.
after = [A, N](started : queues.#Queue[()], then : () <- (..N) -> A) -> () <- (..N) -> A {
	() {
		_ = started.take()
		then()
	}
}

// A task that says that it has started, and then does not end unless it is cancelled.
running = (started : queues.#Queue[()], value : String) <- (released : #State[Array[String]]) {
	() {
		ensure(
			() {
				started.offer(())
				clock.sleep(20000)
				value
			},
			() {
				_ = released.update((names : Array[String]) -> Array[String] { arrays.append(names, arrays.of(value)) })
				()
			},
		)
	}
}

// Runs 'body' and prints the names that it released, in order.
releasing = [N](body : () <- (..N, #State[Array[String]]) -> ()) {
	(_, names) = states.run(arrays.of(), body)
	print("released " <> strings.join(arrays.sort(names), " "))
}

structured = () {
	releasing(() {
		print(show(tasks.all(arrays.of(waiting(30, "a"), waiting(20, "b"), waiting(10, "c")))))
	})
	releasing(() {
		started = queues.bounded[()](1)
		print(show(tasks.race(arrays.of(after(started, waiting(10, "fast")), running(started, "slow")))))
		print(show(tasks.timeout(time.milliseconds(30), waiting(20000, "late"))))
		print(show(tasks.timeout(time.seconds(20), waiting(1, "early"))))
	})
	releasing(() {
		started = queues.bounded[()](1)
		print(show(catch(() {
			tasks.all(arrays.of(
				after(started, () -> Int { raise("boom") }),
				() -> Int {
					_ = running(started, "cancelled")()
					1
				},
			))
		})))
	})
	print(show(tasks.both(() { 1 }, () { "two" })))
	print(show(tasks.map(arrays.range(0, 100), (n : Int) { n * n }, limit = 8) |> arrays.sum))
	print(show(tasks.all(arrays.init(1000, (n : Int) -> () -> Int { () { n } })) |> arrays.sum))
	testing.equal(tasks.map(arrays.of(), (n : Int) { n }), arrays.of())
}

// Computes without end, in a function that cannot wait.
endless = (n : Int) -> Int { endless({ n + 1 } % 1000) }

// The same in a function that can, because it calls a function that it is given.
circling = (step : (Int) -> Int, n : Int) -> Int { circling(step, step(n)) }

// Cancellation reaches a task that computes, and leaves a cleanup alone.
cancelled = () {
	briefly = time.milliseconds(20)
	print(show(tasks.timeout(briefly, () { endless(0) })))
	print(show(tasks.timeout(briefly, () { circling((n : Int) -> Int { n }, 0) })))
	releasing(() <- (released : #State[Array[String]]) {
		print(show(tasks.timeout(briefly, () {
			ensure(() { 1 }, () {
				clock.sleep(60)
				released.put(arrays.of("whole"))
			})
		})))
	})
	// So can a task that waits for its turn to change a state, which then is still free for the others.
	_ = states.run(0, () <- (count : #State[Int], timer : #Clock) {
		slowly = (n : Int) -> Int {
			timer.sleep(2)
			n + 1
		}
		changes = tasks.all(arrays.init(100, (_ : Int) -> () <- (#Clock) -> Option[Int] {
			() { tasks.timeout(briefly, () { count.update(slowly) }) }
		}))
		done = arrays.length(arrays.filter(changes, (change : Option[Int]) { options.is_some(change) }))
		testing.equal((done < 100, count.update((n : Int) -> Int { n + 1 }) > done), (#True(), #True()))
	})
	()
}

shared_state = () {
	(_, total) = states.run(0, () <- (count : #State[Int]) {
		_ = tasks.map(arrays.range(0, 10000), (n : Int) -> Int { count.update((total : Int) -> Int { total + n }) })
		()
	})
	testing.equal(total, 49995000)
	// Each task takes a number of its own, so no two read the same value.
	_ = states.run(0, () {
		taken = tasks.map(arrays.range(0, 10000), (_ : Int) -> Int {
			states.modify((n : Int) -> (Int, Int) { (n + 1, n) })
		})
		testing.equal(arrays.sort(taken), arrays.range(0, 10000))
	})
	()
}

pipelines = () {
	queue = queues.bounded[Int](4)
	(_, total) = tasks.both(
		() {
			arrays.each(arrays.range(0, 10000), queue.offer)
			queue.close()
		},
		() { arrays.sum(queues.drain(queue)) },
	)
	print(show(total))
	jobs = queues.bounded[Int](8)
	results = queues.unbounded[Int]()
	_ = tasks.all(arrays.of(
		() {
			arrays.each(arrays.range(0, 100), jobs.offer)
			jobs.close()
		},
		() {
			_ = tasks.replicate(4, () { queues.each(jobs, (n : Int) { results.offer(n * n) }) })
			results.close()
		},
	))
	print(show(arrays.sum(queues.drain(results))))
	testing.equal(results.take(), #None())
	empty = queues.bounded[String](1)
	print(show(tasks.timeout(time.milliseconds(20), () { empty.take() })))
}

flaky = (times : Int) <- (tries : #State[Int], fail : #Fail[String]) -> String {
	count = tries.update((count : Int) -> Int { count + 1 })
	count > times |> (#True()) { "after " <> show(count) } & (#False()) { fail.raise("failed " <> show(count)) }
}

scheduling = () {
	milliseconds = (found : Array[time.#Duration]) {
		arrays.map(found, (duration : time.#Duration) { duration.milliseconds })
	}
	base = time.milliseconds(100)
	print(show(milliseconds(schedules.delays(schedules.exponential(base), 6))))
	print(show(milliseconds(schedules.delays(
		schedules.exponential(base) |> schedules.capped(time.seconds(1)) |> schedules.limited(6),
		20,
	))))
	print(show(milliseconds(schedules.delays(schedules.recurs(3), 20))))
	random.seeded(1, () {
		print(show(milliseconds(schedules.delays(schedules.jittered(schedules.spaced(base)), 5))))
	})
	clock.virtual(0, () {
		(found, _) = states.run(0, () {
			schedules.retry(() { flaky(3) }, schedules.exponential(base))
		})
		print(found <> " at " <> show(clock.ticks()))
		(failed, _) = states.run(0, () {
			catch(() { schedules.retry(() { flaky(9) }, schedules.recurs(2)) })
		})
		print(show(failed))
		(stopped, _) = states.run(0, () {
			catch(() {
				schedules.retry(() { flaky(9) }, schedules.recurs(5), again = (error : String) { error != "failed 2" })
			})
		})
		print(show(stopped))
		(last, _) = states.run(0, () <- (tries : #State[Int]) {
			schedules.repeat(
				() { tries.update((count : Int) -> Int { count + 1 }) },
				schedules.recurs(9),
				again = (count : Int) { count < 4 },
			)
		})
		print(show(last))
	})
}

configuration = () {
	settings = @schema.of((
		port     = schema.default(schema.int, 8080),
		hosts    = schema.array(schema.string),
		debug    = schema.optional(schema.bool),
		mode     = schema.one_of("fast", "safe"),
		database = @schema.of((url = schema.string, pool = schema.int |> schema.minimum(1))),
		limits   = schema.optional(@schema.of((rate = schema.float))),
	))
	load = (pairs : Array[(String, String)]) {
		variables = maps.of_array(pairs)
		catch(() {
			config.from(settings, (name : String) -> Option[String] { maps.get(variables, name) }, prefix = "APP_")
		})
		|> (#Ok(found)) { print(show(found)) }
		 & (#Error(failure)) { print(schema.report(failure.issues)) }
	}
	load(arrays.of(
		("APP_HOSTS", "a.example, b.example"),
		("APP_DEBUG", "true"),
		("APP_MODE", "safe"),
		("APP_DATABASE_URL", "postgres://db"),
		("APP_DATABASE_POOL", "5"),
	))
	load(arrays.of(
		("APP_PORT", "http"),
		("APP_MODE", "slow"),
		("APP_DATABASE_POOL", "0"),
		("APP_LIMITS_RATE", "x"),
	))
}

main = () {
	structured()
	cancelled()
	shared_state()
	pipelines()
	scheduling()
	configuration()
}
