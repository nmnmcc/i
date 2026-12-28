// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	std/data/strings,
	(raise) = std/failures,
	(#None, #Some) = std/options,
	(#Clock, elapsed) = std/system/clock,
	std/system/console,
	std/system/time,
	std/testing,
)

(
	what_is_opened_last_is_closed_first,
	a_scope_ends_by_a_failure,
	a_scope_ends_by_cancellation,
	a_task_ends_with_its_scope,
	cleanups_run_at_the_same_time_for_tasks,
	a_cleanup_follows_a_body,
	a_step_is_done_as_a_whole,
	a_cleanup_cannot_be_cancelled,
	an_ended_scope_takes_no_cleanup,
)

// A resource that says when it is opened and closed.
open = (name : String) <- (_ : scopes.#Scope, _ : console.#Console) -> String {
	scopes.acquire(
		() {
			console.print("open " <> name)
			name
		},
		(name : String) { console.print("close " <> name) },
	)
}

// What 'body' writes, line by line.
printed_lines = [N](body : () <- (..N, console.#Console) -> ()) -> Array[String] {
	strings.lines(console.capture("", body).output)
}

// What was opened later can use what was opened before it.
what_is_opened_last_is_closed_first = () <- (clock : #Clock) {
	lines = printed_lines(() {
		scopes.run(() {
			log = open("log")
			_ = tasks.start(() { scopes.ensure(() { clock.sleep(20000) }, () { console.print("stop writer") }) })
			clock.sleep(1)
			base = open("base")
			console.print("use " <> log <> " and " <> base)
			scopes.defer(() { console.print("deferred") })
		})
		console.print("done")
	})
	expected = arrays.of(
		"open log",
		"open base",
		"use log and base",
		"deferred",
		"close base",
		"stop writer",
		"close log",
		"done",
	)
	testing.equal(lines, expected)
}

a_scope_ends_by_a_failure = () {
	lines = printed_lines(() {
		raised = testing.raises(() {
			scopes.run(() {
				_ = open("a")
				raise("failed")
			})
		})
		console.print(raised)
	})
	testing.equal(lines, arrays.of("open a", "close a", "failed"))
}

a_scope_ends_by_cancellation = () <- (clock : #Clock) {
	lines = printed_lines(() {
		found = tasks.timeout(time.milliseconds(20), () {
			scopes.run(() {
				_ = open("a")
				clock.sleep(20000)
			})
		})
		testing.equal(found, #None())
	})
	testing.equal(lines, arrays.of("open a", "close a"))
}

a_task_ends_with_its_scope = () <- (clock : #Clock) {
	left = scopes.run(() { tasks.start(() { clock.sleep(20000) }) })
	testing.equal(left.await(), tasks.#Cancelled())
	testing.equal(clock.now(), 946684800000)
}

// Ending a scope takes as long as the slowest cleanup, and not as long as all of them.
cleanups_run_at_the_same_time_for_tasks = () <- (clock : #Clock) {
	took = elapsed(() {
		scopes.run(() {
			arrays.each(arrays.range(0, 100), (_ : Int) {
				_ = tasks.start(() { scopes.ensure(() { clock.sleep(20000) }, () { clock.sleep(30) }) })
				()
			})
			clock.sleep(10)
		})
	})
	testing.equal(took.milliseconds, 40)
}

a_cleanup_follows_a_body = () {
	lines = printed_lines(() {
		testing.equal(scopes.ensure(() { 1 }, () { console.print("after a result") }), 1)
		raised = testing.raises(() {
			scopes.ensure(() { raise("boom") }, () { console.print("after a failure") })
		})
		testing.equal(raised, "boom")
	})
	testing.equal(lines, arrays.of("after a result", "after a failure"))
}

// Takes jobs, and does what it has taken to the end, however it is cancelled.
worker = (jobs : queues.#Queue[Int]) <- (done : states.#State[Array[Int]], clock : #Clock) -> () {
	scopes.uncancellable(() {
		scopes.cancellable(jobs.take) |> (#None()) { () } & (#Some(job)) {
			clock.sleep(60)
			_ = done.update((before) { arrays.append(before, arrays.of(job)) })
			()
		}
	})
	worker(jobs)
}

a_step_is_done_as_a_whole = () {
	jobs = queues.unbounded[Int]()
	arrays.each(arrays.of(1, 2, 3), jobs.offer)
	(_, done) = states.run(arrays.of(), () { tasks.timeout(time.milliseconds(70), () { worker(jobs) }) })
	testing.equal(done, arrays.of(1, 2))
	testing.equal(jobs.take(), #Some(3))
}

a_cleanup_cannot_be_cancelled = () <- (clock : #Clock) {
	lines = printed_lines(() {
		found = tasks.timeout(time.milliseconds(20), () {
			scopes.ensure(() { clock.sleep(20000) }, () {
				scopes.uncancellable(() { scopes.cancellable(() { clock.sleep(60) }) })
				console.print("whole")
			})
		})
		testing.equal(found, #None())
	})
	testing.equal(lines, arrays.of("whole"))
	testing.equal(clock.now(), 946684800080)
}

an_ended_scope_takes_no_cleanup = () {
	ended = scopes.run(() <- (scope : scopes.#Scope) { scope })
	defer_late = () { scopes.defer(() { () }) <- (ended) }
	testing.equal(testing.panics(defer_late), "scopes.defer: the scope has ended.")
}
