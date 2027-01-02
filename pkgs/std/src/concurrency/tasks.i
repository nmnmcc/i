// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Tasks: functions that run at the same time, on all processors of the computer. What tasks do that do not wait for each
// other can happen in any order. A task that waits holds no thread, so there can be as many as memory holds. They can
// share any value, because values cannot change. They share the services of their caller, such as its console and its
// log. The environment variable I_PROCESSORS limits how many processors a program uses.
//
// Concurrency is structured: no task runs longer than the function that started it, or than the scope that it was
// started in. When a task fails, or when its result is no longer wanted, the others are cancelled. A cancelled task
// ends where it waits, such as in 'clock.sleep' or on a queue, and if it computes, where a function next calls itself.
// Who cancels it waits until it has ended and has cleaned up.
//
// A panic of any task stops the program, after every task has cleaned up. Nothing has to wait for the task to hear of
// it.
//
//     (user, orders) = tasks.both(() { load_user(id) }, () { load_orders(id) })

(
	std/collections/arrays,
	(#Scope) = std/concurrency/scopes,
	(if, show) = std/core,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	std/system/time/time,
)

(
	#Task(..),
	#Cancelled(..),
	Exit,
	start,
	all,
	replicate,
	map,
	both,
	race,
	race_first,
	contest,
	timeout,
)

run_within = [A, N](wait : () -> (), body : () <- (..N) -> A) -> Option[A] {
	race_first(arrays.of(() {
		wait()
		#None()
	}, () { #Some(body()) }))
}

run_all : [A, N](Int, Int, (Int) <- (..N) -> A) <- (..N) -> Array[A] = @extern("i_p_run_all", pure = #True())

run_both : [A, B, N, M](() <- (..N) -> A, () <- (..M) -> B) <- (..N, ..M) -> (A, B) =
	@extern("i_p_run_both", pure = #True())

run_race : [A, N](count : Int, needs_result : Bool, task : (Int, () -> ()) <- (..N) -> A) <- (..N) -> A =
	@extern("i_p_run_race", pure = #True())

launch : [A, N](() <- (..N) -> A, () -> A, (A) -> String, (() -> (), () -> ()) -> (Bool) -> ()) <- (..N) -> (() -> A, () -> ()) =
	@extern("i_p_launch", pure = #True())

leave : [A]() -> A = @extern("i_p_leave", pure = #True())

// A #Task is a task that runs beside the code that started it.
#Task = [A, E](
	// Waits until the task has ended, and says how it ended.
	await = () -> Exit[A, E],
	// Waits until the task has ended, and returns its result or raises its failure. A task that joins one that was
	// cancelled ends like it.
	join = () <- (#Fail[E]) -> A,
	// Cancels the task, and returns when it has ended.
	cancel = () -> (),
)

// #Cancelled says that a task was cancelled before it ended.
#Cancelled = ()

// Exit is how a task has ended: with its result, with the failure that it raised, or cancelled.
Exit = [A, E] #Ok[A] | #Error[E] | #Cancelled

// start starts a task that runs until it ends or the scope of the caller does, whichever is first:
//
//     scopes.run(() {
//         _ = tasks.start(send_heartbeats)
//         download()
//     })
//
// A failure is kept for those who wait for the task. If none waits when it happens, it is also written to standard
// error; a task that is to fail without a word catches its failures itself.
start = [A, E, N](body : () <- (..N, #Fail[E]) -> A) <- (scope : #Scope) -> #Task[A, E] {
	(await, cancel) = launch(
		() -> Exit[A, E] { catch(body) },
		() -> Exit[A, E] { #Cancelled() },
		(exit : Exit[A, E]) -> String {
			exit
			|> (#Ok(_)) { "" }
			 & (#Error(error)) { show(error) }
			 & (#Cancelled()) { "" }
		},
		scope.adopt,
	)
	#Task(
		await = await,
		join = () <- (_ : #Fail[E]) -> A {
			await()
			|> (#Ok(value)) { value }
			 & (#Error(error)) { raise(error) }
			 & (#Cancelled()) { leave[Never]() }
		},
		cancel = cancel,
	)
}

// all runs all the tasks at the same time, so that they can wait for each other, and returns their results in the order
// of the tasks. The first failure cancels the others and is raised to the caller. Because it starts every task at once,
// use 'map' for many tasks of one kind.
all = [A, N](tasks : Array[() <- (..N) -> A]) -> Array[A] {
	count = arrays.length(tasks)
	run_all(count, count, (index) -> A { arrays.at(tasks, index)() })
}

// replicate runs 'count' copies of 'task' at the same time, such as the workers of a queue, and returns their results.
// A 'count' below 1 runs none.
replicate = [A, N](count : Int, task : () <- (..N) -> A) -> Array[A] {
	run_all(count, count, (_) -> A { task() })
}

// map applies 'change' to the elements, at most 'concurrency' of them at the same time, and returns the results in the
// order of the elements. The first failure cancels the other tasks and is raised to the caller. A 'concurrency' below 1
// stops the program.
map = [A, B, N](items : Array[A], change : (A) <- (..N) -> B, concurrency : Int = 16) -> Array[B] {
	@if(concurrency > 0, (), panic("tasks.map: 'concurrency' must be greater than 0."))
	run_all(arrays.length(items), concurrency, (index) -> B { change(arrays.at(items, index)) })
}

// both runs two tasks of different types at the same time, and returns their results. The first failure cancels the
// other task and is raised to the caller.
both = [A, B, N, M](first : () <- (..N) -> A, second : () <- (..M) -> B) -> (A, B) {
	run_both(first, second)
}

// race returns the result of the first task that returns one, and cancels the others. If all fail, it raises the first
// failure. Without a task, it stops the program.
race = [A, N](tasks : Array[() <- (..N) -> A]) -> A {
	@if(arrays.is_empty(tasks), panic("tasks.race: there is no task."), ())
	run_race(arrays.length(tasks), needs_result = #True(), (index, _) -> A { arrays.at(tasks, index)() })
}

// race_first returns the result, or raises the failure, of the task that ends first, and cancels the others. Without a
// task, it stops the program.
race_first = [A, N](tasks : Array[() <- (..N) -> A]) -> A {
	@if(arrays.is_empty(tasks), panic("tasks.race_first: there is no task."), ())
	contest(arrays.length(tasks), (index, _) -> A { arrays.at(tasks, index)() })
}

// contest runs 'task' for each number below 'count'. The result is that of the first that ends, or of the first that
// calls the function that it receives, which cancels the others at once. 'queues.select' is made of this. A 'count'
// below 1 stops the program.
contest = [A, N](count : Int, task : (Int, () -> ()) <- (..N) -> A) -> A {
	@if(count > 0, (), panic("tasks.contest: there is no task."))
	run_race(count, needs_result = #False(), task)
}

// timeout returns the result of 'task', or '#None' if it was cancelled because it did not end within 'duration'.
timeout = [A, N](duration : time.#Duration, task : () <- (..N) -> A) <- (clock : #Clock) -> Option[A] {
	run_within(() { clock.sleep(duration.milliseconds) }, task)
}
