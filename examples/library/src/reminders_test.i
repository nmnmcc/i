// SPDX-License-Identifier: GPL-3.0-or-later

// The tests of 'reminders', with a database in memory and a clock that starts on Saturday, 1 January 2000.

(
	library/lending,
	library/reminders,
	library/tables,
)

(
	whoever_has_a_late_book_is_reminded_each_monday,
)

whoever_has_a_late_book_is_reminded_each_monday = () <- (clock : #Clock) {
	sqlite.memory(() {
		tables.prepare()
		reminders.prepare()
		book = lending.add_book("Emma", "Jane Austen")
		_ = lending.lend(book, lending.enroll("Ada"), 1)
		captured = console.capture("", () {
			scopes.run(() {
				_ = tasks.start(() { reminders.run(poll = time.hours(1)) })
				clock.sleep(time.days(14).milliseconds)
			})
		})
		testing.equal(
			strings.lines(captured.output),
			arrays.of(
				"2000-01-03: Ada is reminded to bring back Emma",
				"2000-01-10: Ada is reminded to bring back Emma",
			),
		)
	})
}
