// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(show) = std/core,
	std/data/strings,
	(csharp) = std/languages,
	(#Clock, elapsed, virtual) = std/system/clock,
	std/system/console,
	std/testing,
)

(
	tasks_wake_in_the_order_of_their_times,
	a_task_that_waits_for_another_lets_time_pass,
	a_task_that_waits_for_its_turn_lets_time_pass,
	a_task_in_the_background_beats,
	time_passes_in_coroutines_and_in_functions_of_net,
	a_clock_inside_a_clock_has_a_time_of_its_own,
	the_time_that_passes_is_measured,
	tasks_that_wait_for_each_other_are_noticed,
	code_outside_of_the_tasks_can_hold_a_state,
	code_outside_of_the_tasks_can_sleep,
	the_clock_of_the_computer_runs,
)

--- csharp pure
using System;
using System.Threading;
using System.Threading.Tasks;

// Runs a function on a thread that belongs to no task, and returns when the function says that it has started.
public static Task Elsewhere(Func<Action, ValueTask> body)
{
    var started = new TaskCompletionSource();
    _ = Task.Run(async () => await body(started.SetResult));
    return started.Task;
}

public static void Work() => Thread.Sleep(50);

// Calls a function from .NET code that cannot wait, so that it holds its thread.
public static long Twice(Func<long, long> body) => body(1) + body(2);

--- i
say = (text : String) <- (clock : #Clock, _ : console.#Console) -> () {
	console.print(show(clock.now()) <> " " <> text)
}

// What 'body' says on a clock that starts at 0.
heard = (body : () <- (clock.#Clock, console.#Console) -> ()) -> Array[String] {
	strings.lines(console.capture("", () { virtual(0, body) }).output)
}

// Those that sleep until the same moment wake one after the other.
tasks_wake_in_the_order_of_their_times = () {
	lines = heard(() <- (clock : #Clock) {
		_ = tasks.map(arrays.of(3000, 1000, 2000, 1000), (delay) {
			clock.sleep(delay)
			say("slept for " <> show(delay))
		})
		say("all")
	})
	expected = arrays.of(
		"1000 slept for 1000",
		"1000 slept for 1000",
		"2000 slept for 2000",
		"3000 slept for 3000",
		"3000 all",
	)
	testing.equal(lines, expected)
}

a_task_that_waits_for_another_lets_time_pass = () {
	lines = heard(() <- (clock : #Clock) {
		queue = queues.bounded[Int](1)
		_ = tasks.both(
			() {
				arrays.each(arrays.range(0, 3), (n) {
					clock.sleep(60000)
					queue.offer(n)
				})
				queue.close()
			},
			() { queues.each(queue, (n) { say("took " <> show(n)) }) },
		)
		()
	})
	testing.equal(lines, arrays.of("60000 took 0", "120000 took 1", "180000 took 2"))
}

a_task_that_waits_for_its_turn_lets_time_pass = () <- (clock : #Clock) {
	(_, total) = states.run(0, () <- (count : states.#State[Int], clock : #Clock) {
		tasks.map(arrays.range(0, 3), (_) {
			count.update((n) {
				clock.sleep(1000)
				n + 1
			})
		})
	})
	testing.equal((total, clock.now()), (3, 946684803000))
}

beat = () <- (clock : #Clock, _ : console.#Console) -> () {
	clock.sleep(1000)
	say("beat")
	beat()
}

a_task_in_the_background_beats = () {
	lines = heard(() <- (clock : #Clock) {
		scopes.run(() {
			_ = tasks.start(beat)
			clock.sleep(2500)
		})
		say("the scope has ended")
	})
	testing.equal(lines, arrays.of("1000 beat", "2000 beat", "2500 the scope has ended"))
}

time_passes_in_coroutines_and_in_functions_of_net = () {
	lines = heard(() <- (clock : #Clock, _ : console.#Console) {
		numbers = (pause : (Int) -> ()) <- (clock : #Clock) -> () {
			clock.sleep(10)
			pause(1)
			clock.sleep(10)
			pause(2)
		}
		coroutines.drive(coroutines.start(numbers), (n) { say("paused with " <> show(n)) })
		sum = twice((n) {
			clock.sleep(n * 100)
			n
		})
		say("twice: " <> show(sum))
	})
	testing.equal(lines, arrays.of("10 paused with 1", "20 paused with 2", "320 twice: 3"))
}

a_clock_inside_a_clock_has_a_time_of_its_own = () {
	lines = heard(() <- (clock : #Clock) {
		_ = tasks.both(
			() {
				virtual(500, () <- (clock : #Clock) {
					clock.sleep(1000000)
					say("in a time of its own")
				})
				say("back")
			},
			() {
				clock.sleep(1)
				say("beside it")
			},
		)
		()
	})
	testing.equal(lines, arrays.of("1000500 in a time of its own", "0 back", "1 beside it"))
}

the_time_that_passes_is_measured = () <- (clock : #Clock) {
	start = clock.ticks()
	testing.equal(elapsed(() {
		clock.sleep(250)
		"done"
	}), (value = "done", milliseconds = 250))
	clock.sleep(-5)
	testing.equal(clock.ticks() - start, 250)
}

tasks_that_wait_for_each_other_are_noticed = () {
	message = testing.panics(() {
		virtual(0, () {
			first = queues.unbounded[Int]()
			second = queues.unbounded[Int]()
			tasks.both(
				() {
					_ = first.take()
					second.offer(1)
				},
				() {
					_ = second.take()
					first.offer(1)
				},
			)
		})
	})
	testing.equal(message, "Every task waits for another one, so none of them can go on.")
}

// A task that waits for the state does not wait for another task.
code_outside_of_the_tasks_can_hold_a_state = () {
	_ = states.run(0, () <- (count : states.#State[Int]) {
		elsewhere((started) {
			_ = count.update((n) {
				started()
				work()
				n + 1
			})
			()
		})
		testing.equal(count.update((n) { n + 1 }), 2)
	})
	()
}

// The time goes on when it has woken such code, which it does not wait for.
code_outside_of_the_tasks_can_sleep = () <- (clock : #Clock) {
	start = clock.now()
	elsewhere((started) {
		started()
		clock.sleep(5)
	})
	work()
	clock.sleep(10)
	testing.equal(clock.now() - start, 10)
}

the_clock_of_the_computer_runs = () {
	testing.real(() <- (clock : #Clock) {
		took = elapsed(() { clock.sleep(20) })
		testing.check(took.milliseconds >= 19, "A sleep of 20 ms took " <> show(took.milliseconds) <> " ms.")
		now = clock.now()
		testing.check(now > 1700000000000, "The clock shows " <> show(now) <> " ms, a time before 2023.")
	})
}
