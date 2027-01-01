// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Cron: times that repeat on the calendar, written as the expressions of the cron of Unix:
//
//     cron.run(cron.of("0 9 * * mon-fri"), (_) { send_report() }, zone = "Europe/Berlin")
//
// An expression has five fields, or six with the seconds first: minute (0-59), hour (0-23), day of the month (1-31),
// month (1-12 or jan-dec), and day of the week (0-7 or sun-sat, where 0 and 7 are Sunday). A field is a list of items
// separated by commas, each of them '*', a number, a range as '9-17', or one of these with a step, as '*/15' and
// '10-40/10'; '5/15' is from 5 to the end in steps of 15. '@yearly', '@monthly', '@weekly', '@daily', and '@hourly'
// stand for the obvious expressions.
//
// When both the day of the month and the day of the week are restricted, a day that matches either is taken, as the
// cron of Unix does: '0 0 13 * fri' is every Friday and every 13th. When one of the two fields starts with '*', a day
// has to match both.
//
// The times are those of a time zone. A time that the clocks skip when they move forward comes as much later as they
// moved. A time that they repeat when they move back comes once, at its first occurrence; but a schedule whose minute
// or hour field starts with '*', such as every 15 minutes, follows elapsed time and runs in both.

(
	std/collections/arrays,
	(if, not, show) = std/core,
	std/data/math,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	std/system/time,
)

(
	#Cron,
	#InvalidSchedule(..),
	parse,
	of,
	next,
	run,
	to_source,
)

// A #Cron is a schedule of times. Each of its fields of numbers is the set of those that it allows, as bits.
#Cron = (
	text     = String,
	seconds  = Int,
	minutes  = Int,
	hours    = Int,
	days     = Int,
	months   = Int,
	weekdays = Int,
	// Whether a day that matches the day of the month or the day of the week is taken, not only one that matches both.
	matches_either = Bool,
	// Whether the schedule runs in both of the times that a change of the clocks repeats.
	follows_elapsed_time = Bool,
)

// #InvalidSchedule says why an expression describes no schedule.
#InvalidSchedule = (message = String)

following : (Array[Int], Bool, Bool, Int, String) -> Int = @extern("i_p_following", pure = #True())

months = arrays.of("jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec")

weekdays = arrays.of("sun", "mon", "tue", "wed", "thu", "fri", "sat")

days_in_month = arrays.of(31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)

expression : (String) -> String =
	  (_ : "@yearly" | "@annually") { "0 0 1 1 *" }
	& ("@monthly") { "0 0 1 * *" }
	& ("@weekly") { "0 0 * * 0" }
	& (_ : "@daily" | "@midnight") { "0 0 * * *" }
	& ("@hourly") { "0 * * * *" }
	& (text) { text }

unsigned = (text : String) -> Int {
	@if(strings.starts_with(text, "+") || strings.starts_with(text, "-"), -1, options.default_value(strings.parse_int(text), -1))
}

field = (
	text  : String,
	name  : String,
	least : Int,
	most  : Int,
	names : Array[String] = arrays.of(),
) <- (_ : #Fail[String]) -> Int {
	number = (part : String) -> Int {
		arrays.find_index(names, (word) { word == part })
		|> (#Some(index)) { index + least }
		 & (#None()) {
			value = unsigned(part)
			@if(
				value < least || value > most,
				raise("the " <> name <> " '" <> part <> "' is not from " <> show(least) <> " to " <> show(most)),
				value,
			)
		 }
	}
	arrays.fold(strings.split(text, ","), 0, (bits, item) {
		slash = options.default_value(strings.index_of(item, "/"), -1)
		step = @if(slash < 0, 1, unsigned(strings.skip(item, slash + 1)))
		@if(step < 1 || step > 2147483647, raise("the step of the " <> name <> " '" <> item <> "' is not a number from 1"), ())
		range = @if(slash < 0, item, strings.take(item, slash))
		(low, high) = @if(range == "*", (least, most), {
			dash = options.default_value(strings.index_of(range, "-"), -1)
			first = number(@if(dash < 0, range, strings.take(range, dash)))
			last = @if(dash < 0, @if(slash < 0, first, most), number(strings.skip(range, dash + 1)))
			(first, @if(most == 7 && last == 0 && first > 0, 7, last))
		})
		@if(high < low, raise("the range of the " <> name <> " '" <> range <> "' ends before it starts"), ())
		arrays.fold(arrays.range(low, high + 1), bits, (set, value) {
			@if({ value - low } % step == 0, math.bit_or(set, math.shift_left(1, value)), set)
		})
	})
}

read = (text : String) <- (_ : #Fail[String]) -> #Cron {
	parts = strings.words(expression(strings.to_lower(strings.trim(text))))
	size = arrays.length(parts)
	@if(size != 5 && size != 6, raise("it has " <> show(size) <> " fields instead of 5 or 6"), ())
	at = (index : Int) -> String { arrays.at(parts, size - 5 + index) }
	wild = (index : Int) -> Bool { strings.starts_with(at(index), "*") }
	seconds = @if(size == 6, field(at(-1), "second", 0, 59), 1)
	minutes = field(at(0), "minute", 0, 59)
	hours = field(at(1), "hour", 0, 23)
	days = field(at(2), "day of the month", 1, 31)
	selected = field(at(3), "month", 1, 12, months)
	week = field(at(4), "day of the week", 0, 7, weekdays)
	either = not(wild(2) || wild(4))
	possible = arrays.exists(arrays.range(1, 13), (month) {
		last = arrays.at(days_in_month, month - 1)
		math.bit_and(selected, math.shift_left(1, month)) != 0 && math.bit_and(days, math.shift_left(2, last) - 2) != 0
	})
	@if(either || possible, (), raise("no month has a day that it allows"))
	#Cron(
		text                 = text,
		seconds              = seconds,
		minutes              = minutes,
		hours                = hours,
		days                 = days,
		months               = selected,
		weekdays             = math.bit_and(math.bit_or(week, math.shift_right(week, 7)), 127),
		matches_either       = either,
		follows_elapsed_time = wild(0) || wild(1),
	)
}

// parse returns the schedule described by 'text', or raises '#InvalidSchedule'.
parse = (text : String) <- (_ : #Fail[#InvalidSchedule]) -> #Cron {
	catch(() { read(text) })
	|> (#Ok(schedule)) { schedule }
	 & (#Error(reason)) { raise(#InvalidSchedule(message = "'" <> text <> "' is not an expression of cron: " <> reason <> ".")) }
}

// of returns the schedule of an expression that the program writes. A text that is none stops the program.
of = (text : String) -> #Cron {
	catch(() { parse(text) })
	|> (#Ok(schedule)) { schedule }
	 & (#Error(#InvalidSchedule(message))) { panic("cron.of: " <> message) }
}

// next returns the first time of the schedule after the instant 'after', in the zone: "UTC" or a name of the time zone
// database, such as "Asia/Tokyo". A zone that does not exist stops the program.
next = (schedule : #Cron, after : time.#Instant, zone : String = "UTC") -> time.#Instant {
	fields = arrays.of(schedule.seconds, schedule.minutes, schedule.hours, schedule.days, schedule.months, schedule.weekdays)
	due = following(fields, schedule.matches_either, schedule.follows_elapsed_time, after.milliseconds, zone)
	time.#Instant(milliseconds = due)
}

// run calls 'task' at every time of the schedule, with the time at which it was due, until it is cancelled. A time that
// passes while 'task' runs is left out, so one call ends before the next starts.
run = [A, N](schedule : #Cron, task : (time.#Instant) <- (..N) -> A, zone : String = "UTC") <- (clock : #Clock) -> Never {
	due = next(schedule, time.#Instant(milliseconds = clock.now()), zone)
	wait_until(due.milliseconds)
	_ = task(due)
	run(schedule, task, zone)
}

// to_source returns what 'show' writes for a schedule.
to_source = (schedule : #Cron) -> String { "cron.of(" <> show(schedule.text) <> ")" }

wait_until = (due : Int) <- (clock : #Clock) -> () {
	left = due - clock.now()
	@if(left > 0, {
		clock.sleep(left)
		wait_until(due)
	}, ())
}
