// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/schedules,
	std/concurrency/states,
	(if, show) = std/core,
	(raise) = std/failures,
	std/system/clock,
	(#Console) = std/system/console,
	std/system/time,
	std/testing,
)

(
	a_schedule_gives_delays,
	delays_vary_at_random,
	a_task_is_tried_again,
	the_last_error_is_raised,
	an_error_can_end_the_tries,
	a_task_is_repeated,
	a_schedule_that_ends_still_ends,
)

base = time.milliseconds(100)

in_milliseconds = (durations : Array[time.#Duration]) { arrays.map(durations, (duration) { duration.milliseconds }) }

a_schedule_gives_delays = () {
	doubling = schedules.exponential(base)
	testing.equal(in_milliseconds(schedules.delays(doubling, 6)), arrays.of(100, 200, 400, 800, 1600, 3200))
	bounded = doubling |> schedules.capped(time.seconds(1)) |> schedules.limited(6)
	testing.equal(in_milliseconds(schedules.delays(bounded, 20)), arrays.of(100, 200, 400, 800, 1000, 1000))
	testing.equal(in_milliseconds(schedules.delays(schedules.exponential(base, factor = 1.5), 3)), arrays.of(100, 150, 225))
	testing.equal(in_milliseconds(schedules.delays(schedules.recurs(3), 20)), arrays.of(0, 0, 0))
	// However many times it is tried, the delay is one that a clock can wait for.
	testing.equal(schedules.exponential(base)(100000), schedules.exponential(base)(100))
}

delays_vary_at_random = () {
	found = in_milliseconds(schedules.delays(schedules.jittered(schedules.spaced(base)), 100))
	is_near = (delay : Int) { delay >= 80 && delay <= 120 }
	testing.check(arrays.all(found, is_near), "A delay is not from 0.8 to 1.2 times as long: " <> show(found))
	testing.check(arrays.length(arrays.distinct(found)) > 20, "The delays hardly vary: " <> show(found))
}

// Fails a number of times.
flaky = (times : Int) <- (tries : states.#State[Int], _ : #Fail[String]) -> String {
	count = tries.update((count) { count + 1 })
	@if(count > times, "after " <> show(count), raise("failed " <> show(count)))
}

// Accepts every error but that of the second try, and writes them all.
noted = (error : String) <- (console : #Console) -> Bool {
	console.write(error <> ";")
	error != "failed 2"
}

a_task_is_tried_again = () {
	took = clock.elapsed(() {
		states.run(0, () { schedules.retry(() { flaky(3) }, schedules.exponential(base)) })
	})
	testing.equal(took, (value = ("after 4", 4), milliseconds = 700))
}

the_last_error_is_raised = () {
	(raised, tries) = states.run(0, () {
		testing.raises(() { schedules.retry(() { flaky(9) }, schedules.recurs(2)) })
	})
	testing.equal((raised, tries), ("failed 3", 3))
}

an_error_can_end_the_tries = () {
	(raised, _) = states.run(0, () {
		testing.raises(() {
			schedules.retry(() { flaky(9) }, schedules.recurs(5), again = (error : String) { error != "failed 2" })
		})
	})
	testing.equal(raised, "failed 2")
	// What 'again' needs is passed on to it.
	said = console.capture("", () {
		states.run(0, () {
			testing.raises(() { schedules.retry(() { flaky(9) }, schedules.recurs(5), again = noted) })
		})
	})
	testing.equal(said.output, "failed 1;failed 2;")
}

a_task_is_repeated = () {
	(last, _) = states.run(0, () <- (tries : states.#State[Int]) {
		schedules.repeat(
			() { tries.update((count) { count + 1 }) },
			schedules.recurs(9),
			again = (count : Int) { count < 4 },
		)
	})
	testing.equal(last, 4)
	(_, times) = states.run(0, () <- (tries : states.#State[Int]) {
		schedules.repeat(() { tries.update((count) { count + 1 }) }, schedules.recurs(9))
	})
	testing.equal(times, 10)
}

a_schedule_that_ends_still_ends = () {
	twice = schedules.recurs(2)
	testing.equal(arrays.length(schedules.delays(schedules.jittered(twice), 9)), 2)
	testing.equal(arrays.length(schedules.delays(twice |> schedules.capped(base), 9)), 2)
}
