// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Instants and durations, counted in milliseconds, and the calendar. Reading the time needs '#Clock', so a test can
// set it. 'compare' and '==' order and compare instants and durations.

(
	(if, show) = std/core,
	std/data/schemas,
	std/data/strings,
	(#Clock) = std/system/clock,
	(#Calendar, #Duration, #Instant, calendar, format, instant, is_zone, parse) = std/system/time/time,
)

(
	#Instant(..),
	#Duration(..),
	#Calendar(..),
	now,
	since_epoch,
	parse,
	format,
	calendar,
	instant,
	is_zone,
	milliseconds,
	seconds,
	minutes,
	hours,
	days,
	add,
	subtract,
	between,
	scale,
	elapsed_since,
	sleep,
	describe,
	schema,
	duration_schema,
)

// The current instant.
now = () <- (clock : #Clock) -> #Instant { #Instant(milliseconds = clock.now()) }

// The instant that is this long after 1970-01-01T00:00:00Z.
since_epoch = (duration : #Duration) -> #Instant { #Instant(milliseconds = duration.milliseconds) }

milliseconds = (count : Int) -> #Duration { #Duration(milliseconds = count) }

seconds = (count : Int) -> #Duration { #Duration(milliseconds = count * 1000) }

minutes = (count : Int) -> #Duration { #Duration(milliseconds = count * 60000) }

hours = (count : Int) -> #Duration { #Duration(milliseconds = count * 3600000) }

days = (count : Int) -> #Duration { #Duration(milliseconds = count * 86400000) }

// A later instant, or a longer duration.
add = (moment : #Instant, duration : #Duration) {
	#Instant(milliseconds = moment.milliseconds + duration.milliseconds)
} & (first : #Duration, second : #Duration) {
	#Duration(milliseconds = first.milliseconds + second.milliseconds)
}

// An earlier instant, or a shorter duration.
subtract = (moment : #Instant, duration : #Duration) {
	#Instant(milliseconds = moment.milliseconds - duration.milliseconds)
} & (first : #Duration, second : #Duration) {
	#Duration(milliseconds = first.milliseconds - second.milliseconds)
}

// The time from the first instant to the second. It is negative if the second is earlier.
between = (from : #Instant, to : #Instant) -> #Duration {
	#Duration(milliseconds = to.milliseconds - from.milliseconds)
}

// A duration that is 'factor' times as long.
scale = (duration : #Duration, factor : Int) -> #Duration {
	#Duration(milliseconds = duration.milliseconds * factor)
}

// The time that has passed since an instant.
elapsed_since = (start : #Instant) -> #Duration { between(start, now()) }

// Waits for a duration. A negative one does not wait.
sleep = (duration : #Duration) <- (clock : #Clock) -> () { clock.sleep(duration.milliseconds) }

// A duration for people, such as "1d 2h 3m 4.005s".
describe = (duration : #Duration) -> String {
	total = duration.milliseconds
	@if(total < 0, "-" <> positive(0 - total), positive(total))
}

// The schema of an instant: a string of ISO 8601, which '@schemas.of' writes for an '#Instant' as well.
schema = schemas.instant

// The schema of a duration: a number of milliseconds.
duration_schema = schemas.duration

positive = (total : Int) -> String {
	part = (count : Int, unit : String, rest : String) -> String {
		@if(count == 0, rest, show(count) <> unit <> @if(rest == "", "", " " <> rest))
	}
	rest_seconds = total % 60000
	whole = rest_seconds / 1000
	fraction = rest_seconds % 1000
	last = @if(
		fraction == 0,
		@if(whole == 0 && total >= 60000, "", show(whole) <> "s"),
		show(whole) <> "." <> strings.pad_start(show(fraction), 3, "0") <> "s",
	)
	part(total / 86400000, "d", part(total / 3600000 % 24, "h", part(total / 60000 % 60, "m", last)))
}
