// SPDX-License-Identifier: GPL-3.0-or-later

// How long tasks and resources live.

(
	(Exit) = std/tasks,
)

brief = time.milliseconds(20)

// A resource that says when it is opened and closed.
open = (name : String) <- (_ : #Scope) -> String {
	scopes.acquire(() {
		print("open " <> name)
		name
	}, (name : String) { print("close " <> name) })
}

// Runs until it is cancelled, and then says so.
beat = (name : String) <- (_ : #Scope) {
	started = queues.bounded[()](1)
	task = tasks.start(() {
		ensure(() {
			started.offer(())
			clock.sleep(20000)
		}, () { print("stop " <> name) })
	})
	_ = started.take()
	task
}

// What was opened later can use what was opened before it, so it is closed first.
order = () {
	print(scopes.run(() {
		log = open("log")
		_ = beat("writer")
		base = open("base")
		print("use " <> log <> " and " <> base)
		"done"
	}))
	// Leaving by a failure or by cancellation makes no difference.
	print(show(catch(() {
		scopes.run(() {
			_ = open("a")
			raise("failed")
		})
	})))
	print(show(tasks.timeout(brief, () {
		scopes.run(() {
			_ = open("b")
			clock.sleep(20000)
		})
	})))
}

ends = () {
	print(show(scopes.run(() -> Array[Exit[Int, String]] {
		good = tasks.start(() { 1 })
		bad = tasks.start(() -> Int { raise("no") })
		slow = tasks.start(() -> Int {
			clock.sleep(20000)
			2
		})
		slow.cancel()
		arrays.of(good.await(), bad.await(), slow.await())
	})))
	// A task that outlives its scope only as a value has ended.
	left = scopes.run(() { beat("left") })
	print(show(left.await()))
	// Ending a scope takes as long as the slowest cleanup, and not as long as all of them.
	took = clock.elapsed(() {
		scopes.run(() {
			_ = arrays.map(arrays.range(0, 100), (_ : Int) {
				tasks.start(() { ensure(() { clock.sleep(20000) }, () { clock.sleep(30) }) })
			})
			clock.sleep(30)
		})
	})
	testing.equal(took.milliseconds < 2000, #True())
	// One that has ended leaves nothing behind.
	print(show(scopes.run(() {
		arrays.sum(arrays.map(arrays.range(0, 10000), (n : Int) { tasks.start(() { n }).join() }))
	})))
}

races = () {
	fails = () -> Int { raise("failed") }
	later = () -> Int {
		clock.sleep(10)
		7
	}
	never = () -> Int {
		clock.sleep(20000)
		0
	}
	print(show(catch(() { tasks.race(arrays.of(fails, later, never)) })))
	print(show(catch(() { tasks.race(arrays.of(fails, fails)) })))
	print(show(catch(() { tasks.race_first(arrays.of(fails, never)) })))
	print(show(catch(() { tasks.race_first(arrays.of(later, never)) })))
}

// Takes jobs, and does what it has taken to the end, however it is cancelled.
worker = (jobs : queues.#Queue[Int]) <- (done : #State[Array[Int]], _ : #Clock) -> () {
	scopes.uncancellable(() {
		scopes.cancellable(jobs.take) |> (#None()) { () } & (#Some(job)) {
			clock.sleep(60)
			_ = done.update((jobs : Array[Int]) { arrays.append(jobs, arrays.of(job)) })
			()
		}
	})
	worker(jobs)
}

whole_steps = () {
	jobs = queues.unbounded[Int]()
	arrays.each(arrays.of(1, 2, 3), jobs.offer)
	(_, done) = states.run(arrays.of(), () { tasks.timeout(brief, () { worker(jobs) }) })
	print("done " <> show(done))
	// Inside a cleanup, nothing can be cancelled.
	print(show(tasks.timeout(brief, () {
		ensure(() { clock.sleep(20000) }, () {
			scopes.uncancellable(() { scopes.cancellable(() { clock.sleep(60) }) })
			print("whole")
		})
	})))
}

main = () {
	order()
	ends()
	races()
	whole_steps()
}
