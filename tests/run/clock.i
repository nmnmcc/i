// SPDX-License-Identifier: GPL-3.0-or-later

// The virtual clock: hours pass at once, in the order in which the tasks would wake, whatever the tasks wait for.

(
	(#Console) = std/console,
)

--- C#
using System;

// Calls a function from .NET code that cannot wait, so that it holds its thread.
public static long Twice(Func<long, long> body) => body(1) + body(2);

--- i
say = (text : String) { print(show(clock.now()) <> " " <> text) }

// Tasks that sleep at the same time wake one after the other, also when they sleep until the same moment.
order = () {
	_ = tasks.map(arrays.of(3000, 1000, 2000, 1000), (delay : Int) {
		clock.sleep(delay)
		say("slept for " <> show(delay))
	})
	say("all")
}

// A task that waits for another one does not keep the time from passing.
waiting = () {
	queue = queues.bounded[Int](1)
	_ = tasks.both(
		() {
			arrays.each(arrays.range(0, 4), (n : Int) {
				clock.sleep(60000)
				queue.offer(n)
			})
			queue.close()
		},
		() { queues.each(queue, (n : Int) { say("took " <> show(n)) }) },
	)
	(_, total) = states.run(0, () <- (count : #State[Int], timer : #Clock) {
		tasks.map(arrays.range(0, 3), (_ : Int) {
			count.update((n : Int) -> Int {
				timer.sleep(1000)
				n + 1
			})
		})
	})
	say("counted to " <> show(total))
}

limits = () {
	say(show(tasks.timeout(time.hours(1), () { clock.sleep(3599999) })))
	say(show(tasks.timeout(time.hours(1), () { clock.sleep(3600001) })))
	say(queues.select(arrays.of(
		() { show(queues.unbounded[Int]().take()) },
		() {
			clock.sleep(5000)
			"nothing came"
		},
	)))
}

// A task in the background, which its scope cancels while it sleeps.
background = () {
	scopes.run(() {
		_ = tasks.start(() { beat() })
		clock.sleep(2500)
	})
	say("the scope has ended")
}

beat = () <- (_ : #Clock, _ : #Console) -> () {
	clock.sleep(1000)
	say("beat")
	beat()
}

// A coroutine that sleeps between its values, and a function that .NET calls.
elsewhere = () <- (timer : #Clock, _ : #Console) -> () {
	numbers = (pause : (Int) -> ()) <- (_ : #Clock) -> () {
		clock.sleep(10)
		pause(1)
		clock.sleep(10)
		pause(2)
	}
	coroutines.drive(coroutines.start(numbers), (n : Int) { say("paused with " <> show(n)) })
	say("twice: " <> show(twice((n : Int) -> Int {
		timer.sleep(n * 100)
		n
	})))
}

// The clock of the test inside of a test.
nested = () {
	_ = tasks.both(
		() {
			clock.virtual(500, () {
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
}

main = () {
	arrays.each(arrays.of(order, waiting, limits, background, elsewhere, nested), (part : () <- (#Clock, #Console) -> ()) {
		clock.virtual(0, part)
	})
}
