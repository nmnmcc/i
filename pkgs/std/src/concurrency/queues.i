// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Queues: how tasks hand values to each other. Those who offer and those who take run at different speeds, and a
// bounded queue keeps the fast side from running ahead: 'offer' waits while the queue is full.
//
//     queue = queues.bounded[Int](16)
//     (_, total) = tasks.both(
//         () {
//             arrays.each(arrays.range(0, 1000), queue.offer)
//             queue.close()
//         },
//         () { arrays.sum(queues.drain(queue)) },
//     )
//
// 'select' waits for several queues at once.
//
// Waiting on a queue is where a cancelled task stops. A program that waits for a value that no task will offer does
// not end.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	std/concurrency/tasks,
	(if) = std/core,
	std/data/math,
	(#None, #Some, Option) = std/options,
)

(
	#Queue(..),
	bounded,
	unbounded,
	sliding,
	dropping,
	select,
	each,
	drain,
)

open : [A](Int, String) -> ((A) -> (), () -> Array[A], () -> ()) = @extern("i_p_open_queue", pure = #True())
rotation : (Int) -> Int = @extern("i_p_rotation", pure = #True())
run_option : [A, N](() -> (), () <- (..N) -> A) <- (..N) -> A = @extern("i_p_run_option", pure = #True())

// What a queue does with a value that is offered to it while it is full.
Surplus = "waits" | "replaces_the_oldest" | "is_dropped"

// A #Queue passes values from those who offer them to those who take them. Those that wait, to offer or to take, are
// served in the order in which they began to wait.
#Queue = [A](
	// Adds a value, and waits while a 'bounded' queue is full. Offering a value after 'close' stops the program.
	offer = (A) -> (),
	// Removes the value that has been in the queue for the longest, and waits while the queue is empty. It is '#None'
	// once the queue is closed and empty.
	take = () -> Option[A],
	// Says that no more values will be offered.
	close = () -> (),
)

// bounded returns a queue that holds at most 'capacity' values: while it is full, 'offer' waits. A 'capacity' below 1
// stops the program.
bounded = [A](capacity : Int) -> #Queue[A] { limited_queue[A]("bounded", capacity, "waits") }

// unbounded returns a queue without a limit: 'offer' never waits.
unbounded = [A]() -> #Queue[A] { queue[A](math.max_int, "waits") }

// sliding returns a queue that keeps the last 'capacity' values: 'offer' never waits, and forgets the oldest value of a
// full queue. A 'capacity' below 1 stops the program.
sliding = [A](capacity : Int) -> #Queue[A] { limited_queue[A]("sliding", capacity, "replaces_the_oldest") }

// dropping returns a queue that keeps the first 'capacity' values: 'offer' never waits, and does nothing if the queue
// is full. A 'capacity' below 1 stops the program.
dropping = [A](capacity : Int) -> #Queue[A] { limited_queue[A]("dropping", capacity, "is_dropped") }

limited_queue = [A](name : String, capacity : Int, surplus : Surplus) -> #Queue[A] {
	@if(capacity > 0, queue[A](capacity, surplus), panic("queues." <> name <> ": 'capacity' must be greater than 0."))
}

// select runs the first of the choices whose turn at a queue comes, and returns its result:
//
//     queues.select(arrays.of(
//         () { inbox.take() |> (#Some(job)) { work(job) } & (#None()) { () } },
//         () { outbox.offer(reply) },
//         () { clock.sleep(1000) },
//     ))
//
// The choices run at the same time until one of them has offered or taken a value, or has ended without. The others are
// cancelled then, and have offered and taken nothing. This holds for what a choice does itself, and not for tasks that
// it starts. If the turn of several has come, any of them may be the one. Without a choice, it stops the program.
select = [A, N](choices : Array[() <- (..N) -> A]) -> A {
	@if(arrays.is_empty(choices), panic("queues.select: there is no choice."), ())
	deciding = rotation(arrays.length(choices))
	tasks.contest(arrays.length(choices), (index : Int, others : () -> ()) -> A {
		run_option(others, arrays.at(choices, { deciding + index } % arrays.length(choices)))
	})
}

// each takes every value and calls 'action' with it, until the queue is closed and empty.
each = [A, N](queue : #Queue[A], action : (A) <- (..N) -> ()) -> () {
	queue.take()
	|> (#Some(value)) {
		action(value)
		each(queue, action)
	}
	 & (#None()) { () }
}

// drain takes every value until the queue is closed and empty, and returns them in the order in which they were taken.
drain = [A](queue : #Queue[A]) -> Array[A] {
	coroutines.collect((emit : (A) -> ()) { each(queue, emit) })
}

queue = [A](capacity : Int, surplus : Surplus) -> #Queue[A] {
	(offer, take, close) = open[A](capacity, surplus)
	#Queue(offer = offer, take = () { arrays.first(take()) }, close = close)
}
