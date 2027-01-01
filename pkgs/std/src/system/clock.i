// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Time. '#Clock' is the service that has it. A function that reads the time or waits names it:
//
//     stamped = (text : String) <- (clock : #Clock) -> String { show(clock.now()) <> " " <> text }
//
// 'main' receives 'live', the clock of the computer. A test provides 'virtual', whose time passes only when the program
// waits for it, so the test is fast and always gives the same result.

(
	#Clock(..),
	live,
	elapsed,
	virtual,
)

wall_clock : () <- (#Foreign) -> Int = @extern("i_p_now", pure = #True())
monotonic : () <- (#Foreign) -> Int = @extern("i_p_ticks", pure = #True())
pause : (Int) <- (#Foreign) -> () = @extern("i_p_sleep", pure = #True())
imagine : [A, N](Int, (() -> Int, (Int) -> ()) <- (..N) -> A) <- (..N) -> A = @extern("i_p_imagine", pure = #True())

// A #Clock is the clock of the program: it tells the time, and waits.
#Clock = (
	// The time of day, in milliseconds since 1970-01-01 UTC. It can jump when the clock of the computer is set.
	now = () -> Int,
	// Milliseconds since an arbitrary moment. They never go backwards, so they measure durations.
	ticks = () -> Int,
	// Waits for a number of milliseconds. A number that is not positive does not wait.
	sleep = (Int) -> (),
)

// live returns the clock of the computer.
live = () <- (foreign : #Foreign) -> #Clock {
	#Clock(
		now   = () { wall_clock() <- (foreign) },
		ticks = () { monotonic() <- (foreign) },
		sleep = (milliseconds) { pause(milliseconds) <- (foreign) },
	)
}

// elapsed runs 'body' and returns its result and how long it took, in milliseconds.
elapsed = [A, N](body : () <- (..N) -> A) <- (clock : #Clock) -> (value = A, milliseconds = Int) {
	start = clock.ticks()
	value = body()
	(value = value, milliseconds = clock.ticks() - start)
}

// virtual runs 'body' with a clock that starts at 'start', whose time passes only while every task that 'body' starts
// waits: for the clock, or for another of these tasks. It is then the time at which the next one that sleeps wakes, at
// once. So an hour takes no time, and tasks that sleep at the same time wake in the order of their times.
//
// If none sleeps, the tasks wait for each other forever, and the program stops. The time does not pass while a task
// waits for something else, such as the network, or for a queue or a state that was made outside of 'body'.
virtual = [A, N](start : Int, body : () <- (..N, #Clock) -> A) -> A {
	imagine(start, (now, sleep) { body() <- (#Clock(now = now, ticks = now, sleep = sleep)) })
}
