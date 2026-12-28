// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(compare, not) = std/core,
	std/data/json,
	std/data/schemas,
	(#None, #Some) = std/options,
	std/system/time,
	std/testing,
)

(
	an_instant_is_read,
	a_text_that_is_no_instant_is_refused,
	an_instant_is_written,
	a_zone_that_does_not_exist_stops_the_program,
	an_instant_outside_the_years_1_to_9999_stops_the_program,
	a_calendar_shows_the_time_of_a_zone,
	a_zone_is_known_by_its_name,
	a_date_has_an_instant,
	a_changed_clock_skips_and_repeats_times,
	durations_are_computed,
	a_duration_is_described,
	instants_are_json,
	sleeping_takes_the_time_of_the_clock,
	every_instant_has_a_text_and_a_calendar,
)

instant = (text : String) -> time.#Instant { options.or_panic(time.parse(text)) }

an_instant_is_read = () {
	testing.equal(time.parse("1970-01-02"), #Some(time.since_epoch(time.days(1))))
	testing.equal(time.parse("1970-01-01T00:01"), #Some(time.since_epoch(time.minutes(1))))
	testing.equal(time.parse("1970-01-01T09:00:00.25+09:00"), #Some(time.since_epoch(time.milliseconds(250))))
	testing.equal(time.parse("1969-12-31T23:59:59Z"), #Some(time.since_epoch(time.seconds(-1))))
}

a_text_that_is_no_instant_is_refused = () {
	texts = arrays.of("", "tomorrow", "2026-02-30", "2026-13-01", "2026-1-1", "2026-01-01T25:00", "2026-01-01 10:00", "10:00")
	testing.each(texts, (text) { testing.equal(time.parse(text), #None()) })
}

an_instant_is_written = () {
	moment = instant("2026-12-24T18:30:00.25+09:00")
	testing.equal(time.format(moment), "2026-12-24T09:30:00.250Z")
	testing.equal(time.format(moment, zone = "Asia/Tokyo"), "2026-12-24T18:30:00.250+09:00")
	testing.equal(time.format(moment, pattern = "yyyy/MM/dd dddd", zone = "Asia/Tokyo"), "2026/12/24 Thursday")
}

a_zone_that_does_not_exist_stops_the_program = () {
	epoch = time.since_epoch(time.days(0))
	testing.equal(testing.panics(() { time.format(epoch, zone = "Mars") }), "time.format: there is no time zone 'Mars'.")
	testing.equal(testing.panics(() { time.calendar(epoch, zone = "Mars") }), "time.calendar: there is no time zone 'Mars'.")
	testing.equal(testing.panics(() { time.instant(2026, 1, 1, zone = "Mars") }), "time.instant: there is no time zone 'Mars'.")
}

an_instant_outside_the_years_1_to_9999_stops_the_program = () {
	far = time.since_epoch(time.days(4000000))
	testing.equal(testing.panics(() { time.format(far) }), "time.format: the instant is outside the years 1 to 9999.")
	testing.equal(testing.panics(() { time.calendar(far) }), "time.calendar: the instant is outside the years 1 to 9999.")
}

a_calendar_shows_the_time_of_a_zone = () {
	shown = time.calendar(instant("2026-12-24T09:30:00.250Z"), zone = "America/New_York")
	testing.equal((shown.year, shown.month, shown.day), (2026, 12, 24))
	testing.equal((shown.hour, shown.minute, shown.second, shown.millisecond), (4, 30, 0, 250))
	// Thursday, and five hours behind.
	testing.equal((shown.weekday, shown.offset), (4, -300))
	testing.equal(time.calendar(instant("2026-12-27")).weekday, 7)
}

a_zone_is_known_by_its_name = () {
	testing.check(time.is_zone("Asia/Tokyo"), "'Asia/Tokyo' is not known.")
	testing.check(not(time.is_zone("Mars/Olympus_Mons")), "'Mars/Olympus_Mons' is known.")
}

a_date_has_an_instant = () {
	testing.equal(time.instant(1970, 1, 2), #Some(time.since_epoch(time.days(1))))
	testing.equal(time.instant(2026, 12, 24, hour = 18, minute = 30, zone = "Asia/Tokyo"), time.parse("2026-12-24T09:30"))
	testing.equal((time.instant(2024, 2, 29), time.instant(2026, 2, 29)), (time.parse("2024-02-29"), #None()))
	testing.equal((time.instant(2026, 13, 1), time.instant(2026, 1, 1, hour = 24)), (#None(), #None()))
}

a_changed_clock_skips_and_repeats_times = () {
	testing.equal(time.instant(2026, 3, 8, hour = 2, minute = 30, zone = "America/New_York"), #None())
	// 01:30 is first at an offset of -4 hours, and an hour later at -5.
	testing.equal(time.instant(2026, 11, 1, hour = 1, minute = 30, zone = "America/New_York"), time.parse("2026-11-01T05:30"))
}

durations_are_computed = () {
	start = instant("2026-12-31")
	testing.equal(time.add(start, time.days(1)), instant("2027-01-01"))
	testing.equal(time.subtract(start, time.hours(1)), instant("2026-12-30T23:00"))
	testing.equal(time.between(instant("2026-12-30"), start), time.hours(24))
	testing.equal(time.between(start, instant("2026-12-30")), time.hours(-24))
	testing.equal(time.add(time.hours(1), time.minutes(30)), time.scale(time.minutes(45), 2))
	testing.equal(time.subtract(time.hours(1), time.seconds(3600)), time.milliseconds(0))
	testing.equal(time.add(base = start, duration = time.days(1)), instant("2027-01-01"))
	testing.equal(time.subtract(base = time.hours(1), duration = time.hours(1)), time.milliseconds(0))
	testing.equal((compare(start, instant("2027-01-01")), compare(time.hours(1), time.minutes(60))), (-1, 0))
}

a_duration_is_described = () {
	cases = arrays.of(
		(0, "0s"),
		(5, "0.005s"),
		(1500, "1.500s"),
		(120000, "2m"),
		(3600000, "1h"),
		(90061001, "1d 1h 1m 1.001s"),
		(-90000, "-1m 30s"),
	)
	testing.each(cases, ((milliseconds, text)) { testing.equal(time.describe(time.milliseconds(milliseconds)), text) })
}

instants_are_json = () {
	testing.equal(schemas.stringify(time.schema, instant("2026-12-24")), "\"2026-12-24T00:00:00Z\"")
	testing.equal(schemas.parse(time.schema, "\"2026-12-24\""), instant("2026-12-24"))
	schemas.#Invalid(issues) = testing.raises(() { schemas.decode(time.schema, "24/12/2026") })
	testing.equal(schemas.report(issues), "$: Expected a date and time, such as 2026-12-24T18:30:00Z.")
	testing.equal(schemas.encode(time.duration_schema, time.seconds(2)), json.parse("2000"))
}

sleeping_takes_the_time_of_the_clock = () {
	start = time.now()
	time.sleep(time.days(400))
	testing.equal(time.elapsed_since(start), time.days(400))
	time.sleep(time.days(-1))
	testing.equal(time.elapsed_since(start), time.days(400))
}

every_instant_has_a_text_and_a_calendar = () {
	testing.property(time.schema, (moment) {
		testing.equal(time.parse(time.format(moment)), #Some(moment))
		date = time.calendar(moment)
		again = time.instant(date.year, month = date.month, day = date.day, hour = date.hour, minute = date.minute, second = date.second, millisecond = date.millisecond)
		testing.equal(again, #Some(moment))
	})
}
