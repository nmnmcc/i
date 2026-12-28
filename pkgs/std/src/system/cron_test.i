// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/tasks,
	(if, show) = std/core,
	(catch) = std/failures,
	(#Some) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	std/system/cron,
	time = (#Instant) = std/system/time,
	std/testing,
)

(
	the_fields_say_which_times,
	a_day_of_either_field_or_of_both,
	the_nicknames_stand_for_their_expressions,
	the_next_leap_day_comes,
	what_is_no_expression_says_why,
	the_times_are_those_that_every_minute_shows,
	a_time_that_the_clocks_skip_comes_later,
	a_time_that_the_clocks_repeat_comes_once_unless_the_schedule_follows_elapsed_time,
	run_calls_the_task_at_each_time,
	a_schedule_is_shown_as_it_is_written,
)

at = (text : String) -> #Instant {
	time.parse(text) |> (#Some(moment)) { moment } & (_) { panic("no instant: " <> text) }
}

// The first 'count' times of the expression after the instant.
following = (expression : String, after : String, count : Int, zone : String = "UTC") -> Array[String] {
	take_from(cron.of(expression), at(after), count, zone, arrays.of[String]())
}

take_from = (schedule : cron.#Cron, after : #Instant, left : Int, zone : String, found : Array[String]) -> Array[String] {
	left == 0
	|> (#True()) { found }
	 & (#False()) {
		due = cron.next(schedule, after, zone)
		take_from(schedule, due, left - 1, zone, arrays.append(found, arrays.of(time.format(due))))
	 }
}

the_fields_say_which_times = () {
	// A Friday.
	testing.equal(following("*/15 9-17 * * mon-fri", "2026-12-25T17:30:00Z", 2), arrays.of("2026-12-25T17:45:00Z", "2026-12-28T09:00:00Z"))
	testing.equal(following("5/20 0 1,15 * *", "2026-01-01T00:25:00Z", 2), arrays.of("2026-01-01T00:45:00Z", "2026-01-15T00:05:00Z"))
	testing.equal(following("0 12 * JAN-feb sun", "2026-02-20T00:00:00Z", 2), arrays.of("2026-02-22T12:00:00Z", "2027-01-03T12:00:00Z"))
	testing.equal(following("0 0 * * 7", "2026-01-01T00:00:00Z", 1), following("0 0 * * 0", "2026-01-01T00:00:00Z", 1))
	// A step longer than the field leaves only its start.
	testing.equal(following("5/2147483647 * * * *", "2026-01-01T00:00:00Z", 2), arrays.of("2026-01-01T00:05:00Z", "2026-01-01T01:05:00Z"))
	testing.equal(following("0 0 * * mon-sun", "2026-01-03T00:00:00Z", 2), arrays.of("2026-01-04T00:00:00Z", "2026-01-05T00:00:00Z"))
	testing.equal(following("*/20 * * * * *", "2026-01-01T00:00:00.500Z", 3), arrays.of("2026-01-01T00:00:20Z", "2026-01-01T00:00:40Z", "2026-01-01T00:01:00Z"))
}

a_day_of_either_field_or_of_both = () {
	testing.equal(following("0 0 13 * fri", "2026-01-01T00:00:00Z", 3), arrays.of("2026-01-02T00:00:00Z", "2026-01-09T00:00:00Z", "2026-01-13T00:00:00Z"))
	testing.equal(following("0 0 */2 * mon", "2026-01-01T00:00:00Z", 2), arrays.of("2026-01-05T00:00:00Z", "2026-01-19T00:00:00Z"))
}

the_nicknames_stand_for_their_expressions = () {
	first = (expression : String) -> Array[String] { following(expression, "2026-03-04T05:06:07Z", 1) }
	testing.equal(first("@hourly"), arrays.of("2026-03-04T06:00:00Z"))
	testing.equal(first("@daily"), arrays.of("2026-03-05T00:00:00Z"))
	testing.equal(first("@weekly"), arrays.of("2026-03-08T00:00:00Z"))
	testing.equal(first("@monthly"), arrays.of("2026-04-01T00:00:00Z"))
	testing.equal(first("@yearly"), arrays.of("2027-01-01T00:00:00Z"))
}

the_next_leap_day_comes = () {
	testing.equal(following("0 0 29 2 *", "2026-01-01T00:00:00Z", 2), arrays.of("2028-02-29T00:00:00Z", "2032-02-29T00:00:00Z"))
}

what_is_no_expression_says_why = () {
	why = (expression : String) -> String {
		catch(() { cron.parse(expression) }) |> (#Ok(_)) { "" } & (#Error(failure)) { failure.message }
	}
	testing.equal(why("61 * * * *"), "'61 * * * *' is not an expression of cron: the minute '61' is not from 0 to 59.")
	said = testing.panics(() { cron.of("61 * * * *") })
	testing.equal(said, "cron.of: " <> why("61 * * * *"))
	refused = arrays.of(
		"",
		"* * *",
		"* 24 * * *",
		"* * 0 * *",
		"* * * 13 *",
		"* * * * 8",
		"a * * * *",
		"5-1 * * * *",
		"*/0 * * * *",
		"1, * * * *",
		"0 0 30 2 *",
		"0 0 31 4,6,9,11 *",
	)
	testing.each(refused, (expression : String) { testing.check(why(expression) != "", "'" <> expression <> "' was accepted") })
	testing.equal(why("0 0 31 4,5 *"), "")
}

// Each minute of two months, with the calendar, and the times that the schedule gives from one to the next, agree.
the_times_are_those_that_every_minute_shows = () {
	start = at("2027-12-30T23:59:00Z")
	minutes = arrays.init(61 * 1440, (index : Int) -> #Instant { time.add(start, time.minutes(index + 1)) })
	agree = (expression : String, allowed : (time.#Calendar) -> Bool) {
		shown = arrays.filter(minutes, (moment : #Instant) -> Bool { allowed(time.calendar(moment)) })
		expected = arrays.map(shown, (moment : #Instant) -> String { time.format(moment) })
		testing.equal(following(expression, "2027-12-30T23:59:00Z", arrays.length(expected)), expected)
	}
	agree("*/7 */5 * * *", (day : time.#Calendar) { day.minute % 7 == 0 && day.hour % 5 == 0 })
	agree("30 23 28-31 * *", (day : time.#Calendar) { day.minute == 30 && day.hour == 23 && day.day >= 28 })
	agree("0 */6 1,2 1 sat", (day : time.#Calendar) {
		day.minute == 0 && day.hour % 6 == 0 && day.month == 1 && { day.day <= 2 || day.weekday == 6 }
	})
}

a_time_that_the_clocks_skip_comes_later = () {
	// In Berlin the clocks move from 2:00 to 3:00 on 29 March 2026.
	testing.equal(following("30 2 * * *", "2026-03-28T12:00:00Z", 2, "Europe/Berlin"), arrays.of("2026-03-29T01:30:00Z", "2026-03-30T00:30:00Z"))
	testing.equal(following("*/30 * * * *", "2026-03-29T00:30:00Z", 3, "Europe/Berlin"), arrays.of("2026-03-29T01:00:00Z", "2026-03-29T01:30:00Z", "2026-03-29T02:00:00Z"))
}

a_time_that_the_clocks_repeat_comes_once_unless_the_schedule_follows_elapsed_time = () {
	// In Berlin the clocks move from 3:00 back to 2:00 on 25 October 2026.
	testing.equal(following("30 2 * * *", "2026-10-24T12:00:00Z", 2, "Europe/Berlin"), arrays.of("2026-10-25T00:30:00Z", "2026-10-26T01:30:00Z"))
	testing.equal(
		following("*/30 * * * *", "2026-10-25T00:00:00Z", 4, "Europe/Berlin"),
		arrays.of("2026-10-25T00:30:00Z", "2026-10-25T01:00:00Z", "2026-10-25T01:30:00Z", "2026-10-25T02:00:00Z"),
	)
}

run_calls_the_task_at_each_time = () <- (clock : #Clock) {
	// The clock of a test starts at midnight of 1 January 2000.
	seen = queues.unbounded[String]()
	scopes.run(() {
		_ = tasks.start(() {
			cron.run(cron.of("*/10 * * * *"), (due : #Instant) {
				seen.offer(time.format(due))
				// The times that pass while a call runs are left out.
				@if(time.format(due) == "2000-01-01T00:20:00Z", clock.sleep(1500000), ())
			})
		})
		clock.sleep(3590000)
	})
	seen.close()
	testing.equal(queues.drain(seen), arrays.of("2000-01-01T00:10:00Z", "2000-01-01T00:20:00Z", "2000-01-01T00:50:00Z"))
}

a_schedule_is_shown_as_it_is_written = () {
	testing.equal(show(cron.of("@daily")), "cron.of(\"@daily\")")
	testing.equal(testing.panics(() { cron.next(cron.of("@daily"), at("2026-01-01T00:00:00Z"), "Nowhere/City") }), "time: there is no time zone Nowhere/City.")
}
