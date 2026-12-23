// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Time. A function that reads the time or waits needs '#Clock'. 'main' receives the real clock; a test provides
// 'fixed', whose time passes only when the program sleeps, so the test is fast and always gives the same result.

(
	(cell) = std/states,
)

(
	#Clock(..),
	now,
	ticks,
	sleep,
	elapsed,
	fixed,
)

#Clock = (
	now   = () -> Int,
	ticks = () -> Int,
	sleep = (Int) -> (),
)

// The time of day, in milliseconds since 1970-01-01 UTC. It can jump when the clock of the computer is set.
now = () <- (clock : #Clock) -> Int { clock.now() }

// Milliseconds since an arbitrary moment. They never go backwards, so they measure durations.
ticks = () <- (clock : #Clock) -> Int { clock.ticks() }

// Waits for a number of milliseconds. A number that is not positive does not wait.
sleep = (milliseconds : Int) <- (clock : #Clock) -> () { clock.sleep(milliseconds) }

// Runs 'body' and measures the time that it takes.
elapsed = [A, N](body : () <- (..N) -> A) <- (clock : #Clock) -> (value = A, milliseconds = Int) {
	start = clock.ticks()
	value = body()
	(value = value, milliseconds = clock.ticks() - start)
}

// Runs 'body' with a clock that starts at 'start' and moves only when the program sleeps, which takes no real time.
fixed = [A, N](start : Int, body : () <- (..N, #Clock) -> A) -> A {
	cell(start, (get : () -> Int, _ : (Int) -> (), update : ((Int) -> Int) -> Int) {
		body() <- (#Clock(
			now   = get,
			ticks = get,
			sleep = (milliseconds : Int) {
				milliseconds > 0 |> (#True()) {
					_ = update((time : Int) -> Int { time + milliseconds })
					()
				} & (#False()) { () }
			},
		))
	})
}
