// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/states,
	std/concurrency/tasks,
	std/options,
	std/system/clock,
	std/system/time,
	std/testing,
)

(
	a_state_lasts_as_long_as_its_run,
	a_change_and_its_answer_are_one_step,
	a_change_can_change_the_same_state,
	no_change_is_lost,
	each_task_takes_a_number_of_its_own,
	a_task_gives_up_waiting_for_its_turn,
	a_task_of_a_change_is_not_inside_it,
	a_state_that_does_not_call_the_change_is_a_mistake,
)

a_state_lasts_as_long_as_its_run = () {
	found = states.run(1, () <- (count : states.#State[Int]) {
		count.put(count.get() + 1)
		testing.equal(count.update((n) { n * 10 }), 20)
		inner = states.run(5, () <- (count : states.#State[Int]) { count.get() })
		testing.equal(inner, (5, 5))
		"done"
	})
	testing.equal(found, ("done", 20))
}

a_change_and_its_answer_are_one_step = () {
	testing.equal(states.run(3, () { states.modify((n : Int) -> (Int, String) { (n + 1, "three") }) }), ("three", 4))
}

a_change_can_change_the_same_state = () {
	(_, last) = states.run(1, () <- (count : states.#State[Int]) {
		count.update((n) { count.update((inner) { inner + n }) * 10 })
	})
	testing.equal(last, 20)
}

no_change_is_lost = () {
	(_, total) = states.run(0, () <- (count : states.#State[Int]) {
		_ = tasks.map(arrays.range(0, 10000), (n : Int) -> Int { count.update((total) { total + n }) })
		()
	})
	testing.equal(total, 49995000)
}

each_task_takes_a_number_of_its_own = () {
	(taken, _) = states.run(0, () {
		tasks.map(arrays.range(0, 10000), (_ : Int) -> Int { states.modify((n : Int) -> (Int, Int) { (n + 1, n) }) })
	})
	testing.equal(arrays.sort(taken), arrays.range(0, 10000))
}

// A task that waits for its turn can be cancelled, and the state is then still free for the others.
a_task_gives_up_waiting_for_its_turn = () {
	_ = states.run(0, () <- (count : states.#State[Int], clock : clock.#Clock) {
		slowly = (n : Int) -> Int {
			clock.sleep(20)
			n + 1
		}
		changes = tasks.map(arrays.range(0, 100), (_ : Int) {
			tasks.timeout(time.milliseconds(50), () { count.update(slowly) })
		}, concurrency = 100)
		// The changes end after 20 and 40 ms. The third one starts, but does not end in time.
		testing.equal(arrays.length(arrays.filter(changes, options.is_some)), 2)
		testing.equal(count.update((n) { n + 1 }), 3)
	})
	()
}

// Two tasks that a change starts would lose what the other one does if they were.
a_task_of_a_change_is_not_inside_it = () {
	message = testing.panics(() {
		clock.virtual(0, () {
			states.run(0, () <- (count : states.#State[Int]) {
				count.update((n) {
					_ = tasks.replicate(2, () { count.update((n) { n + 1 }) })
					n
				})
			})
		})
	})
	testing.equal(message, "Every task waits for another one, so none of them can go on.")
}

a_state_that_does_not_call_the_change_is_a_mistake = () {
	broken = states.#State[Int](get = () { 0 }, put = (_) { () }, update = (_) { 0 })
	message = testing.panics(() { states.modify((n : Int) -> (Int, Int) { (n, n) }) <- (broken) })
	testing.equal(message, "states.modify: 'update' did not call its function.")
}
