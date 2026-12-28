// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Schedules: when to try again, and when to do something again. A schedule is a function from the number of delays so
// far to the next one, or '#None' to stop, so you can write your own:
//
//     doubling = schedules.exponential(time.milliseconds(100))
//         |> schedules.capped(time.seconds(5))
//         |> schedules.limited(10)
//     text = schedules.retry(() { files.read("settings.json") }, doubling)
//
// To bound the whole time that the tries take, put them in 'tasks.timeout'.

(
	std/collections/arrays,
	(to_float, to_int) = std/core,
	std/data/math,
	(catch) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	(#Random) = std/system/random,
	std/system/time,
)

(
	Schedule,
	recurs,
	spaced,
	exponential,
	limited,
	capped,
	jittered,
	delays,
	retry,
	repeat,
)

// The argument counts the delays so far, from 0. 'N' is what the schedule needs, such as '(#Random)' or '()'.
Schedule = [N](Int) <- (..N) -> Option[time.#Duration]

// Tries again 'times' times, without waiting.
recurs = (times : Int) -> Schedule[()] { limited(spaced(time.milliseconds(0)), times) }

// Waits for the same time before every try, without end.
spaced = (delay : time.#Duration) -> Schedule[()] { (_ : Int) -> Option[time.#Duration] { #Some(delay) } }

// Waits for 'base' before the first try, and 'factor' times as long as before for each further one, without end.
exponential = (base : time.#Duration, factor : Float = 2.0) -> Schedule[()] {
	(count : Int) -> Option[time.#Duration] {
		length = to_float(base.milliseconds) * math.pow(factor, to_float(count))
		// Longer than anyone waits, and still a number of milliseconds that an 'Int' holds.
		#Some(time.milliseconds(to_int(math.min(length, 1.0e15))))
	}
}

// The schedule with at most 'times' delays.
limited = [N](schedule : Schedule[(..N)], times : Int) -> Schedule[(..N)] {
	(count : Int) -> Option[time.#Duration] { count < times |> (#True()) { schedule(count) } & (#False()) { #None() } }
}

// The schedule with no delay longer than 'longest'.
capped = [N](schedule : Schedule[(..N)], longest : time.#Duration) -> Schedule[(..N)] {
	(count : Int) -> Option[time.#Duration] {
		schedule(count)
		|> (#Some(delay)) { #Some(time.milliseconds(math.min(delay.milliseconds, longest.milliseconds))) }
		 & (#None()) { #None() }
	}
}

// The schedule with each delay made between 0.8 and 1.2 times as long, at random, so that programs that failed at the
// same time do not all try again at the same time.
jittered = [N](schedule : Schedule[(..N)]) -> Schedule[(..N, #Random)] {
	(count : Int) -> Option[time.#Duration] {
		schedule(count)
		|> (#Some(delay)) {
			factor = 0.8 + random.float() * 0.4
			#Some(time.milliseconds(to_int(to_float(delay.milliseconds) * factor)))
		}
		 & (#None()) { #None() }
	}
}

// The first delays of a schedule, at most 'count' of them.
delays = [N](schedule : Schedule[(..N)], count : Int) -> Array[time.#Duration] {
	collect(schedule, count, arrays.of())
}

collect = [N](schedule : Schedule[(..N)], count : Int, before : Array[time.#Duration]) -> Array[time.#Duration] {
	arrays.length(before) < count
	|> (#True()) {
		schedule(arrays.length(before))
		|> (#Some(delay)) { collect(schedule, count, arrays.append(before, arrays.of(delay))) }
		 & (#None()) { before }
	}
	 & (#False()) { before }
}

// Runs 'task', and again after each delay of the schedule while it fails with an error that 'again' accepts. The
// result is that of the first run that succeeds. When no further try follows, the last error is raised.
retry = [A, E, N, M](
	task     : () <- (..N, #Fail[E]) -> A,
	schedule : Schedule[(..M)],
	again    : (E) <- (..N) -> Bool = (_ : E) { #True() },
) -> A {
	retry_from(task, schedule, again, 0)
}

retry_from = [A, E, N, M](
	task     : () <- (..N, #Fail[E]) -> A,
	schedule : Schedule[(..M)],
	again    : (E) <- (..N) -> Bool,
	count    : Int,
) <- (clock : #Clock, fail : #Fail[E]) -> A {
	catch(task)
	|> (#Ok(value)) { value }
	 & (#Error(error)) {
		again(error)
		|> (#True()) { schedule(count) } & (#False()) { #None() }
		|> (#Some(delay)) {
			clock.sleep(delay.milliseconds)
			retry_from(task, schedule, again, count + 1)
		}
		 & (#None()) { fail.raise(error) }
	 }
}

// Runs 'task', and again after each delay of the schedule while 'again' accepts its result. The result is that of the
// last run. A failure ends the repetition.
repeat = [A, N, M](
	task     : () <- (..N) -> A,
	schedule : Schedule[(..M)],
	again    : (A) <- (..N) -> Bool = (_ : A) { #True() },
) -> A {
	repeat_from(task, schedule, again, 0)
}

repeat_from = [A, N, M](task : () <- (..N) -> A, schedule : Schedule[(..M)], again : (A) <- (..N) -> Bool, count : Int) <- (clock : #Clock) -> A {
	value = task()
	again(value)
	|> (#True()) { schedule(count) } & (#False()) { #None() }
	|> (#Some(delay)) {
		clock.sleep(delay.milliseconds)
		repeat_from(task, schedule, again, count + 1)
	}
	 & (#None()) { value }
}
