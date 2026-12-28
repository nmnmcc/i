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
	std/concurrency/coroutines,
	(if, to_float, to_int) = std/core,
	std/data/math,
	(catch, raise) = std/failures,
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

// Schedule is a function from the number of delays so far, counted from 0, to the next delay, or '#None' to stop. 'N'
// is what the schedule needs, such as '(#Random)' or '()'.
Schedule = [N](Int) <- (..N) -> Option[time.#Duration]

// recurs returns a schedule that tries again 'count' times, without waiting.
recurs = (count : Int) -> Schedule[()] { limited(spaced(time.milliseconds(0)), count) }

// spaced returns a schedule that waits 'delay' before every try, without end.
spaced = (delay : time.#Duration) -> Schedule[()] { (_) { #Some(delay) } }

// exponential returns a schedule that waits 'base' before the first try, and 'factor' times as long as before for each
// further one, without end. No delay is longer than 10^15 milliseconds.
exponential = (base : time.#Duration, factor : Float = 2.0) -> Schedule[()] {
	(count) {
		length = to_float(base.milliseconds) * math.pow(factor, to_float(count))
		#Some(time.milliseconds(to_int(math.min(length, longest_milliseconds))))
	}
}

// Longer than anyone waits, and still a number of milliseconds that an 'Int' holds.
longest_milliseconds = 1.0e15

// limited returns 'schedule' with at most 'count' delays.
limited = [N](schedule : Schedule[(..N)], count : Int) -> Schedule[(..N)] {
	(so_far) { @if(so_far < count, schedule(so_far), #None()) }
}

// capped returns 'schedule' with no delay longer than 'longest'.
capped = [N](schedule : Schedule[(..N)], longest : time.#Duration) -> Schedule[(..N)] {
	(count) {
		options.map(schedule(count), (delay) { time.milliseconds(math.min(delay.milliseconds, longest.milliseconds)) })
	}
}

// jittered returns 'schedule' with each delay made between 0.8 and 1.2 times as long, at random, so that programs that
// failed at the same time do not all try again at the same time.
jittered = [N](schedule : Schedule[(..N)]) -> Schedule[(..N, #Random)] {
	(count) {
		options.map(schedule(count), (delay) {
			factor = 0.8 + random.float() * 0.4
			time.milliseconds(to_int(to_float(delay.milliseconds) * factor))
		})
	}
}

// delays returns the first delays of 'schedule', at most 'count' of them.
delays = [N](schedule : Schedule[(..N)], count : Int) -> Array[time.#Duration] {
	coroutines.collect((emit : (time.#Duration) -> ()) { each_delay(schedule, 0, count, emit) })
}

// Calls 'action' with each delay of the schedule from 'index' to before 'count', until there are no more.
each_delay = [N](schedule : Schedule[(..N)], index : Int, count : Int, action : (time.#Duration) -> ()) -> () {
	delay = @if(index < count, schedule(index), #None())
	delay
	|> (#Some(delay)) {
		action(delay)
		each_delay(schedule, index + 1, count, action)
	}
	 & (#None()) { () }
}

// retry runs 'task', and again after each delay of 'schedule' while it fails with a failure that 'again' accepts. The
// result is that of the first run that succeeds. When no further try follows, it raises the last failure.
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
) <- (clock : #Clock) -> A {
	catch(task)
	|> (#Ok(value)) { value }
	 & (#Error(error)) {
		delay = @if(again(error), schedule(count), #None())
		delay
		|> (#Some(delay)) {
			clock.sleep(delay.milliseconds)
			retry_from(task, schedule, again, count + 1)
		}
		 & (#None()) { raise(error) }
	 }
}

// repeat runs 'task', and again after each delay of 'schedule' while 'again' accepts its result. The result is that of
// the last run. A failure ends the repetition.
repeat = [A, N, M](
	task     : () <- (..N) -> A,
	schedule : Schedule[(..M)],
	again    : (A) <- (..N) -> Bool = (_ : A) { #True() },
) -> A {
	repeat_from(task, schedule, again, 0)
}

repeat_from = [A, N, M](
	task     : () <- (..N) -> A,
	schedule : Schedule[(..M)],
	again    : (A) <- (..N) -> Bool,
	count    : Int,
) <- (clock : #Clock) -> A {
	value = task()
	delay = @if(again(value), schedule(count), #None())
	delay
	|> (#Some(delay)) {
		clock.sleep(delay.milliseconds)
		repeat_from(task, schedule, again, count + 1)
	}
	 & (#None()) { value }
}
