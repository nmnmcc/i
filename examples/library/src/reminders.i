// SPDX-License-Identifier: GPL-3.0-or-later

// Reminders: every Monday morning, whoever has a book that should be back is told. Each Monday is a job in the
// database, so a server that did not run then sends the reminders when it starts, and several servers send them once.

(
	lending = library/lending,
)

(
	prepare,
	run,
)

mondays = jobs.queue("reminders", @schemas.of[(day = String)]())

prepare = () { jobs.prepare() }

// Adds a job every Monday at 9, and does the jobs, until it is cancelled.
run = (poll : time.#Duration = time.minutes(1)) {
	_ = tasks.both(
		() { jobs.every(mondays, "mondays", cron.of("0 9 * * mon"), (due) { (day = time.format(due, "yyyy-MM-dd")) }) },
		() { jobs.work(mondays, remind, poll = poll) },
	)
	()
}

remind = (monday : (day = String)) {
	arrays.each(lending.overdue(), (entry : (String, String)) {
		print(monday.day <> ": " <> entry.1 <> " is reminded to bring back " <> entry.0)
	})
}
