// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Things that are costly to make and that one task uses at a time, such as connections. A pool makes one when a task
// needs it and none is free, keeps it for the next task, and never has more of them than its size:
//
//     pools.run(connect, close, (pool) {
//         tasks.map(questions, (question) { pool.use((connection) { ask(connection, question) }) }, concurrency = 100)
//     }, size = 8)
//
// The tasks that wait for one are served in order. The one that was used last is used first, so that a program with
// little to do keeps few of them busy.

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if) = std/core,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Ok, or_raise) = std/results,
	(#Clock) = std/system/clock,
	std/system/time,
)

(
	#Pool(..),
	#Full(..),
	run,
)

// A #Pool lends the things that it makes to one task at a time each. 'run' provides one.
#Pool = [A, E](
	// Calls a function with one that nobody else uses meanwhile, and returns what the function returns. It raises what
	// the function raises, what making one raises, and '#Full' when all are in use for longer than the pool lets a task
	// wait. Once 'run' has returned, it panics: that is a mistake of a task which the function that was given to 'run'
	// did not start itself.
	use = [B, N]((A) <- (..N) -> B) <- (..N, #Fail[E | #Full]) -> B,
)

// #Full says that all were in use for longer than the pool lets a task wait.
#Full = ()

// run calls 'body' with a pool of at most 'size' things that 'open' makes, and returns what 'body' returns. It closes
// them with 'close', which answers its own failures, when 'body' has ended and nobody uses them any more. A task waits
// for one as long as 'patience' says. Before one is used again, 'works' receives it and for how many milliseconds
// nobody has used it, and one that does not work is replaced. A 'size' below 1 stops the program.
run = [A, E, B, N, M, L](
	open     : () <- (..N, #Fail[E]) -> A,
	close    : (A) <- (..M, #Fail[Never]) -> (),
	body     : (#Pool[A, E]) <- (..L) -> B,
	size     : Int = 8,
	patience : time.#Duration = time.seconds(5),
	works    : (A, Int) <- (..N) -> Bool = (_ : A, _ : Int) -> Bool { #True() },
) <- (clock : #Clock) -> B {
	@if(size > 0, (), panic("pools.run: 'size' must be greater than 0."))
	slots = queues.bounded[()](size)
	arrays.each(arrays.range(0, size), (_) { slots.offer(()) })
	empty : List[(A, Int)] = #Nil()
	states.cell(empty, (read, put, update) {
		idle = states.#State(get = read, put = put, update = update)
		take = () -> Option[(A, Int)] {
			states.modify((items : List[(A, Int)]) -> (List[(A, Int)], Option[(A, Int)]) {
				items |> (#Nil()) { (items, #None()) } & (#Cons(first, more)) { (more, #Some(first)) }
			}) <- (idle)
		}
		discard = (item : A) {
			catch(() { close(item) }) |> (#Ok(_)) { () }
		}
		next = () <- (_ : #Fail[E]) -> A {
			take()
			|> (#None()) { open() }
			 & (#Some((item, since))) {
				@if(works(item, clock.ticks() - since), item, {
					discard(item)
					next()
				})
			 }
		}
		// The pool opens and checks resources with the services of 'run'.
		// The task borrowing one supplies its own failure handler.
		acquire = bound((_ : ()) { catch(next) })
		// Each permit is returned even if opening or using a resource fails.
		lend = [R, P](work : (A) <- (..P) -> R) <- (_ : #Fail[E | #Full]) -> R {
			states.cell[Bool, _](#False(), (has_slot, mark, _) {
				// The caller can be cancelled between the end of the race and its
				// return. Record the permit in the task that takes it.
				reserve = () {
					scopes.uncancellable(() {
						scopes.cancellable(slots.take)
						|> (#None()) { panic("pools.use: the function that was given to 'run' has returned, so the pool is closed.") }
						 & (#Some(_)) { mark(#True()) }
					})
				}
				scopes.uncancellable(() {
					scopes.ensure(() {
						scopes.cancellable(() {
							tasks.race_first(arrays.of(reserve, () {
								clock.sleep(patience.milliseconds)
								raise(#Full())
							}))
						})
						item = or_raise(acquire(()))
						scopes.ensure(
							() { scopes.cancellable(() { work(item) }) },
							() {
								_ = update((items) { #Cons((item, clock.ticks()), items) })
								()
							},
						)
					}, () { @if(has_slot(), slots.offer(()), ()) })
				})
			})
		}
		end = () {
			arrays.each(arrays.range(0, size), (_) {
				_ = slots.take()
				()
			})
			slots.close()
			lists.each(read(), ((item, _)) { discard(item) })
		}
		scopes.ensure(() { body(#Pool[A, E](use = lend)) }, end)
	})
}
