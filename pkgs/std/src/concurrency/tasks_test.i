// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(if, not, show) = std/core,
	(raise) = std/failures,
	(#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock, elapsed) = std/system/clock,
	std/system/time,
	std/testing,
)

(
	all_tasks_run_at_the_same_time,
	a_limit_bounds_the_tasks_that_run,
	replicate_runs_copies_of_a_task,
	many_tasks_run,
	two_tasks_have_results_of_their_own_types,
	a_failure_cancels_the_others,
	the_first_success_wins_a_race,
	the_first_end_wins_a_strict_race,
	a_race_without_a_task_is_a_mistake,
	a_task_has_a_limit_of_time,
	a_task_in_the_background_has_an_end,
	a_task_decides_that_it_has_won,
	a_task_that_computes_is_cancelled,
	more_tasks_compute_than_there_are_processors,
	a_task_is_cancelled_after_a_cleanup_that_computes,
	many_tasks_are_cancelled_in_real_time,
	a_cleanup_is_not_cancelled,
	a_task_does_not_see_what_another_one_set,
	a_task_sees_what_was_set_when_it_was_made,
	a_task_of_a_virtual_clock_has_its_turn_until_it_waits,
)

// A service of the caller is inherited when a task starts. Changing it inside a call is local to the call.
#Mark = (active = Bool)

is_marked = () <- (mark : #Mark) -> Bool { mark.active }

marked = [A, N](body : () <- (..N, #Mark) -> A) -> A { body() <- (#Mark(active = #True())) }

unmarked = [A, N](body : () <- (..N, #Mark) -> A) -> A { body() <- (#Mark(active = #False())) }

// The names of the tasks that have ended, in order.
Ended = states.#State[Array[String]]

// A task that takes this time, and says when it ends, also by being cancelled.
waiting = (milliseconds : Int, value : String) <- (clock : #Clock, ended : Ended) {
	() {
		scopes.ensure(
			() {
				clock.sleep(milliseconds)
				value
			},
			() {
				_ = ended.update((names) { arrays.append(names, arrays.of(value)) })
				()
			},
		)
	}
}

all_tasks_run_at_the_same_time = () {
	took = elapsed(() {
		states.run(arrays.of(), () { tasks.all(arrays.of(waiting(30, "a"), waiting(20, "b"), waiting(10, "c"))) })
	})
	testing.equal(took.value, (arrays.of("a", "b", "c"), arrays.of("c", "b", "a")))
	testing.equal(took.milliseconds, 30)
	testing.equal(tasks.map(arrays.of(), (n : Int) { n }), arrays.of())
}

a_limit_bounds_the_tasks_that_run = () <- (clock : #Clock) {
	running = (concurrency : Int) {
		elapsed(() { tasks.map(arrays.range(0, 10), (_ : Int) { clock.sleep(100) }, concurrency = concurrency) }).milliseconds
	}
	testing.equal((running(1), running(3), running(10), running(99)), (1000, 400, 100, 100))
}

replicate_runs_copies_of_a_task = () {
	testing.equal(tasks.replicate(3, () { 1 }), arrays.of(1, 1, 1))
	testing.equal(tasks.replicate(0, () { 1 }), arrays.of())
}

many_tasks_run = () {
	testing.equal(arrays.sum(tasks.all(arrays.init(10000, (n : Int) -> () -> Int { () { n } }))), 49995000)
	testing.equal(tasks.map(arrays.range(0, 1000), (n) { n * n }), arrays.init(1000, (n) { n * n }))
}

two_tasks_have_results_of_their_own_types = () { testing.equal(tasks.both(() { 1 }, () { "two" }), (1, "two")) }

a_failure_cancels_the_others = () <- (clock : #Clock) {
	(raised, ended) = states.run(arrays.of(), () {
		testing.raises(() {
			tasks.all(arrays.of(
				() {
					clock.sleep(10)
					raise("boom")
				},
				waiting(20000, "cancelled"),
			))
		})
	})
	testing.equal((raised, ended), ("boom", arrays.of("cancelled")))
	testing.equal(clock.now(), 946684800010)
}

fails = () -> String { raise("failed") }

the_first_success_wins_a_race = () {
	(won, ended) = states.run(arrays.of(), () {
		tasks.race(arrays.of(waiting(20, "slow"), waiting(10, "fast"), fails))
	})
	testing.equal((won, ended), ("fast", arrays.of("fast", "slow")))
	testing.equal(testing.raises(() { tasks.race(arrays.of(fails, fails)) }), "failed")
}

the_first_end_wins_a_strict_race = () {
	(raised, _) = states.run(arrays.of(), () {
		testing.raises(() { tasks.race_first(arrays.of(fails, waiting(10, "late"))) })
	})
	testing.equal(raised, "failed")
	(won, _) = states.run(arrays.of(), () { tasks.race_first(arrays.of(waiting(20, "slow"), waiting(10, "fast"))) })
	testing.equal(won, "fast")
}

a_race_without_a_task_is_a_mistake = () {
	none : Array[() -> Int] = arrays.of()
	testing.equal(testing.panics(() { tasks.race(none) }), "tasks.race: there is no task.")
	testing.equal(testing.panics(() { tasks.race_first(none) }), "tasks.race_first: there is no task.")
	testing.equal(testing.panics(() { tasks.contest(0, (index, _) { index }) }), "tasks.contest: there is no task.")
	testing.equal(testing.panics(() { tasks.contest(-1, (index, _) { index }) }), "tasks.contest: there is no task.")
}

a_task_has_a_limit_of_time = () <- (clock : #Clock) {
	(found, ended) = states.run(arrays.of(), () {
		early = tasks.timeout(time.seconds(1), waiting(999, "early"))
		(early, tasks.timeout(time.seconds(1), waiting(1001, "late")))
	})
	testing.equal((found, ended), ((#Some("early"), #None()), arrays.of("early", "late")))
	testing.equal(clock.now(), 946684801999)
}

a_task_in_the_background_has_an_end = () <- (clock : #Clock) {
	scopes.run(() {
		good = tasks.start(() { 1 })
		bad = tasks.start(() -> Int { raise("no") })
		slow = tasks.start(() -> Int {
			clock.sleep(20000)
			2
		})
		slow.cancel()
		testing.equal((good.await(), bad.await(), slow.await()), (#Ok(1), #Error("no"), tasks.#Cancelled()))
		testing.equal(good.join(), 1)
		testing.equal(testing.raises(bad.join), "no")
	})
	// One that has ended leaves nothing behind.
	sum = scopes.run(() {
		arrays.sum(arrays.map(arrays.range(0, 10000), (n : Int) { tasks.start(() { n }).join() }))
	})
	testing.equal(sum, 49995000)
}

a_task_decides_that_it_has_won = () <- (clock : #Clock) {
	(won, ended) = states.run(arrays.of(), () {
		tasks.contest(count = 2, (index : Int, win : () -> ()) {
			index
			|> (0) {
				clock.sleep(10)
				win()
				clock.sleep(1000)
				"decided"
			}
			 & (_) { waiting(20, "other")() }
		})
	})
	testing.equal((won, ended), ("decided", arrays.of("other")))
	testing.equal(clock.now(), 946684801010)
}

// Computes without end, in a function that cannot wait.
endless = (n : Int) -> Int { endless({ n + 1 } % 1000) }

// The same in a function that can, because it calls a function that it is given.
circling = (step : (Int) -> Int, n : Int) -> Int { circling(step, step(n)) }

// Time does not pass on a virtual clock while a task computes.
a_task_that_computes_is_cancelled = () {
	testing.real(() {
		briefly = time.milliseconds(20)
		testing.equal(tasks.timeout(briefly, () { endless(0) }), #None())
		testing.equal(tasks.timeout(briefly, () { circling((n : Int) -> Int { n }, 0) }), #None())
	})
}

// Each has its turn, and so has what cancels it.
more_tasks_compute_than_there_are_processors = () {
	testing.real(() {
		ended = tasks.map(arrays.range(0, 60), (n : Int) {
			tasks.timeout(time.milliseconds(10), () {
				n % 2 |> (0) { endless(0) } & (_) { circling((n : Int) -> Int { n }, 0) }
			})
		}, concurrency = 20)
		testing.equal(arrays.count(ended, options.is_none), 60)
	})
}

counted = (n : Int) -> Int { @if(n == 0, 0, counted(n - 1)) }

a_task_is_cancelled_after_a_cleanup_that_computes = () {
	testing.real(() {
		ended = tasks.timeout(time.milliseconds(2), () {
			_ = scopes.ensure(() { 0 }, () {
				_ = counted(5000000)
				()
			})
			endless(0)
		})
		testing.equal(ended, #None())
	})
}

many_tasks_are_cancelled_in_real_time = () {
	testing.real(() <- (clock : #Clock) {
		found = tasks.map(arrays.range(0, 1000), (n : Int) {
			@if(
				n % 2 == 0,
				tasks.timeout(time.seconds(60), () { clock.sleep(1) }),
				tasks.timeout(time.milliseconds(1), () { clock.sleep(60000) }),
			)
		}, concurrency = 1000)
		testing.equal(arrays.count(found, options.is_none), 500)
	})
}

a_cleanup_is_not_cancelled = () <- (clock : #Clock) {
	(found, whole) = states.run(#False(), () <- (whole : states.#State[Bool]) {
		tasks.timeout(time.milliseconds(20), () {
			scopes.ensure(() { clock.sleep(10) }, () {
				clock.sleep(60)
				whole.put(#True())
			})
		})
	})
	testing.equal(found, #None())
	testing.check(whole, "The cleanup was cancelled before it had ended.")
}

spin = (count : Int, value : Int) -> Int {
	@if(count == 0, value, spin(count - 1, { value * 31 + count } % 1000003))
}

// Two tasks can use different instances of the same service.
a_task_does_not_see_what_another_one_set = () {
	unmarked(() {
		marks = tasks.map(arrays.range(0, 40), (index : Int) {
			tasks.map(arrays.range(0, 5), (round : Int) {
				before = is_marked()
				marked(() { testing.not_equal(spin(150000, index + round), -1) })
				(before, is_marked())
			}, concurrency = 1)
		})
		seen = arrays.count(arrays.concat(marks), ((before, after)) { before || after })
		testing.check(seen == 0, show(seen) <> " tasks saw what another one had set.")
	})
}

a_task_sees_what_was_set_when_it_was_made = () {
	unmarked(() {
		found = states.run(#False(), () <- (inside : states.#State[Bool]) {
			marked(() {
				(seen, _) = tasks.both(is_marked, () { () })
				_ = inside.update((_) { seen })
				()
			})
		})
		testing.check(found.1, "The task did not see the mark.")
		testing.check(not(is_marked()), "The mark stayed after 'marked' had returned.")
	})
}

// Real time passes while the first task computes, which must not change the order.
a_task_of_a_virtual_clock_has_its_turn_until_it_waits = () {
	slow : (Int) -> Int = (n) { @if(n < 2, n, slow(n - 1) + slow(n - 2)) }
	(_, names) = states.run(arrays.of[String](), () <- (ended : Ended) {
		note = (name : String) { ended.update((names) { arrays.append(names, arrays.of(name)) }) }
		tasks.both(() {
			_ = slow(28)
			note("first")
		}, () { note("second") })
	})
	testing.equal(names, arrays.of("first", "second"))
}
