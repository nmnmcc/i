// SPDX-License-Identifier: GPL-3.0-or-later

// Reminders: every Monday morning, whoever has a book that should be back is told. Each Monday is a job in the
// database, so a server that did not run then sends the reminders when it starts, and several servers send them once.

(
	library/lending,
)

(
	prepare,
	run,
)

mondays = jobs.queue("reminders", @schemas.of[(day = String)]())

// prepare creates the table of the jobs, unless it is there.
prepare = () -> () { jobs.prepare() }

// run adds a job every Monday at 9, and does the jobs, until it is cancelled. 'poll' is how long it waits before it
// looks for jobs again.
run = (poll : time.#Duration = time.minutes(1)) -> () {
	_ = tasks.both(
		() { jobs.every(mondays, "mondays", cron.of("0 9 * * mon"), (due) { (day = time.format(due, "yyyy-MM-dd")) }) },
		() { jobs.work(mondays, remind, poll = poll) },
	)
	()
}

remind = (monday : (day = String)) {
	arrays.each(lending.overdue(), (loan) {
		print(monday.day <> ": " <> loan.member <> " is reminded to bring back " <> loan.title)
	})
}
