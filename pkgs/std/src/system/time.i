// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Instants and durations, counted in milliseconds, and the calendar. Reading the time needs '#Clock', so a test can
// set it. 'compare' and '==' order and compare instants and durations.
//
//     deadline = time.add(time.now(), time.days(14))
//     due = time.format(deadline, zone = "Europe/Berlin") // such as "2027-01-11T09:00:00+01:00"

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

// now returns the current instant.
now = () <- (clock : #Clock) -> #Instant { #Instant(milliseconds = clock.now()) }

// since_epoch returns the instant that is 'duration' after 1970-01-01T00:00:00Z.
since_epoch = (duration : #Duration) -> #Instant { #Instant(milliseconds = duration.milliseconds) }

// milliseconds returns a duration of 'count' milliseconds.
milliseconds = (count : Int) -> #Duration { #Duration(milliseconds = count) }

// seconds returns a duration of 'count' seconds.
seconds = (count : Int) -> #Duration { #Duration(milliseconds = count * 1000) }

// minutes returns a duration of 'count' minutes.
minutes = (count : Int) -> #Duration { #Duration(milliseconds = count * 60000) }

// hours returns a duration of 'count' hours.
hours = (count : Int) -> #Duration { #Duration(milliseconds = count * 3600000) }

// days returns a duration of 'count' days of 24 hours.
days = (count : Int) -> #Duration { #Duration(milliseconds = count * 86400000) }

// add returns the instant that is 'duration' after 'base', or the sum of two durations.
add =
	  (base : #Instant, duration : #Duration) -> #Instant { #Instant(milliseconds = base.milliseconds + duration.milliseconds) }
	& (base : #Duration, duration : #Duration) -> #Duration { #Duration(milliseconds = base.milliseconds + duration.milliseconds) }

// subtract returns the instant that is 'duration' before 'base', or what is left of the duration 'base' without
// 'duration'.
subtract =
	  (base : #Instant, duration : #Duration) -> #Instant { #Instant(milliseconds = base.milliseconds - duration.milliseconds) }
	& (base : #Duration, duration : #Duration) -> #Duration { #Duration(milliseconds = base.milliseconds - duration.milliseconds) }

// between returns the time from the instant 'from' to the instant 'to'. It is negative if 'to' is the earlier one.
between = (from : #Instant, to : #Instant) -> #Duration {
	#Duration(milliseconds = to.milliseconds - from.milliseconds)
}

// scale returns a duration that is 'factor' times as long as 'duration'.
scale = (duration : #Duration, factor : Int) -> #Duration {
	#Duration(milliseconds = duration.milliseconds * factor)
}

// elapsed_since returns the time that has passed since the instant 'start'.
elapsed_since = (start : #Instant) -> #Duration { between(start, now()) }

// sleep waits for 'duration'. A negative one does not wait.
sleep = (duration : #Duration) <- (clock : #Clock) -> () { clock.sleep(duration.milliseconds) }

// describe returns a duration as people read it, such as "1d 2h 3m 4.005s".
describe = (duration : #Duration) -> String {
	count = duration.milliseconds
	@if(count < 0, "-" <> describe_milliseconds(-count), describe_milliseconds(count))
}

// schema is the schema of an instant: a string of ISO 8601, which '@schemas.of' writes for an '#Instant' as well.
schema = schemas.instant

// duration_schema is the schema of a duration: a number of milliseconds.
duration_schema = schemas.duration

// A number of milliseconds that is not negative, as 'describe' writes it.
describe_milliseconds = (count : Int) -> String {
	part = (amount : Int, unit : String, rest : String) -> String {
		@if(amount == 0, rest, show(amount) <> unit <> @if(rest == "", "", " " <> rest))
	}
	below_a_minute = count % 60000
	whole = below_a_minute / 1000
	fraction = below_a_minute % 1000
	last = @if(
		fraction == 0,
		@if(whole == 0 && count >= 60000, "", show(whole) <> "s"),
		show(whole) <> "." <> strings.pad_start(show(fraction), 3, "0") <> "s",
	)
	part(count / 86400000, "d", part(count / 3600000 % 24, "h", part(count / 60000 % 60, "m", last)))
}
