// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/queues,
	std/concurrency/schedules,
	std/concurrency/scopes,
	(#State) = std/concurrency/states,
	std/concurrency/tasks,
	(if) = std/core,
	std/data/schema,
	(catch, raise) = std/failures,
	std/jobs,
	(#None, #Some) = std/options,
	(#Sql) = std/sql,
	std/sql/sqlite,
	(#Clock) = std/system/clock,
	std/system/cron,
	time = (#Instant) = std/system/time,
	std/testing,
)

(
	a_job_is_done_once,
	a_job_is_part_of_the_transaction_that_adds_it,
	jobs_are_done_when_they_are_due,
	a_key_adds_a_job_once,
	a_job_that_fails_is_tried_again_and_then_kept,
	a_job_that_cannot_be_read_fails,
	workers_do_what_is_added_while_they_run,
	a_lease_is_renewed_while_a_job_runs,
	a_job_that_its_worker_stops_is_due_again,
	a_worker_that_is_gone_leaves_its_job_until_the_lease_is_over,
	a_job_that_stops_its_workers_fails,
	a_handler_can_ask_about_its_attempt,
	a_failure_that_trying_again_cannot_help_is_kept_at_once,
	every_time_of_a_schedule_adds_one_job_however_many_programs_add_it,
	times_that_pass_while_no_program_runs_are_made_up_for_once,
)

mails = jobs.queue("mail", schema.string)

// Runs 'body' with a database in memory that has the table of the jobs.
prepared = [A, N](body : () <- (..N, #Sql) -> A) -> A {
	sqlite.memory(() {
		jobs.prepare()
		body()
	})
}

a_job_is_done_once = () {
	prepared(() {
		seen = queues.unbounded[String]()
		testing.equal(jobs.add(mails, "hello"), #True())
		testing.equal(jobs.waiting(mails), 1)
		testing.equal(jobs.drain(mails, (mail : String) { seen.offer(mail) }), 1)
		testing.equal((jobs.drain(mails, (_ : String) { () }), jobs.waiting(mails)), (0, 0))
		seen.close()
		testing.equal(queues.drain(seen), arrays.of("hello"))
	})
}

a_job_is_part_of_the_transaction_that_adds_it = () {
	prepared(() <- (db : #Sql) {
		_ = catch(() {
			db.transaction(() {
				_ = jobs.add(mails, "lost")
				raise("no")
			})
		})
		testing.equal(jobs.waiting(mails), 0)
	})
}

jobs_are_done_when_they_are_due = () <- (clock : #Clock) {
	prepared(() {
		seen = queues.unbounded[String]()
		note = (mail : String) { seen.offer(mail) }
		_ = jobs.add(mails, "later", delay = time.seconds(60))
		_ = jobs.add(mails, "now")
		testing.equal(jobs.drain(mails, note), 1)
		clock.sleep(59999)
		testing.equal(jobs.drain(mails, note), 0)
		clock.sleep(1)
		testing.equal(jobs.drain(mails, note), 1)
		seen.close()
		testing.equal(queues.drain(seen), arrays.of("now", "later"))
	})
}

a_key_adds_a_job_once = () {
	prepared(() {
		first = jobs.add(mails, "a", key = "welcome 1")
		again = jobs.add(mails, "b", key = "welcome 1")
		testing.equal((first, again, jobs.waiting(mails)), (#True(), #False(), 1))
		testing.equal(jobs.drain(mails, (_ : String) { () }), 1)
		testing.equal(jobs.add(mails, "c", key = "welcome 1"), #True())
	})
}

a_job_that_fails_is_tried_again_and_then_kept = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "hello")
		twice = schedules.spaced(time.seconds(1)) |> schedules.limited(1)
		failing = (_ : String) { raise("busy") }
		testing.equal(jobs.drain(mails, failing, retry = twice), 1)
		// Not before the delay of the schedule.
		testing.equal(jobs.drain(mails, failing, retry = twice), 0)
		clock.sleep(1000)
		testing.equal(jobs.drain(mails, failing, retry = twice), 1)
		testing.equal(jobs.waiting(mails), 0)
		testing.equal(jobs.failed(mails), arrays.of((id = 1, value = #Some("hello"), error = "\"busy\"")))
		testing.equal(jobs.retry_failed(mails, 1), #True())
		testing.equal(jobs.retry_failed(mails, 1), #False())
		testing.equal(jobs.drain(mails, (_ : String) { () }), 1)
		testing.equal((jobs.waiting(mails), arrays.length(jobs.failed(mails))), (0, 0))
	})
}

a_job_that_cannot_be_read_fails = () {
	prepared(() {
		_ = jobs.add(mails, "seven")
		numbers = jobs.queue("mail", schema.int)
		testing.equal(jobs.drain(numbers, (_ : Int) { () }), 1)
		found = jobs.failed(numbers)
		testing.equal(arrays.map(found, (job) { (job.value, job.error != "") }), arrays.of((#None(), #True())))
	})
}

workers_do_what_is_added_while_they_run = () <- (clock : #Clock) {
	prepared(() {
		seen = queues.unbounded[String]()
		scopes.run(() {
			_ = tasks.start(() { jobs.work(mails, (mail : String) { seen.offer(mail) }, workers = 2) })
			clock.sleep(5000)
			_ = jobs.add(mails, "one")
			_ = jobs.add(mails, "two")
			clock.sleep(2000)
		})
		seen.close()
		testing.equal(arrays.sort(queues.drain(seen)), arrays.of("one", "two"))
	})
}

a_lease_is_renewed_while_a_job_runs = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "slow")
		(runs, _) = states.run(0, () <- (count : #State[Int]) {
			scopes.run(() {
				_ = tasks.start(() {
					jobs.work(mails, (_ : String) {
						_ = count.update((before : Int) { before + 1 })
						clock.sleep(180000)
					}, workers = 2)
				})
				clock.sleep(185000)
			})
			count.get()
		})
		testing.equal((runs, jobs.waiting(mails)), (1, 0))
	})
}

a_job_that_its_worker_stops_is_due_again = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "hello")
		once = schedules.recurs(0)
		scopes.run(() {
			_ = tasks.start(() { jobs.work(mails, (_ : String) { clock.sleep(10000) }, retry = once) })
			clock.sleep(1000)
		})
		// The stopped attempt does not count, so one that may be tried only once is tried.
		testing.equal(jobs.drain(mails, (_ : String) { () }, retry = once), 1)
		testing.equal((jobs.waiting(mails), arrays.length(jobs.failed(mails))), (0, 0))
	})
}

a_worker_that_is_gone_leaves_its_job_until_the_lease_is_over = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "hello")
		testing.equal(testing.panics(() { jobs.drain(mails, (_ : String) { panic("gone") }) }), "gone")
		testing.equal(jobs.drain(mails, (_ : String) { () }), 0)
		clock.sleep(60000)
		testing.equal(jobs.drain(mails, (_ : String) { () }), 1)
		testing.equal(jobs.waiting(mails), 0)
	})
}

a_job_that_stops_its_workers_fails = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "poison")
		once = schedules.recurs(0)
		testing.equal(testing.panics(() { jobs.drain(mails, (_ : String) { panic("gone") }, retry = once) }), "gone")
		clock.sleep(60000)
		testing.equal(jobs.drain(mails, (_ : String) { () }, retry = once), 1)
		error = "The worker stopped during the last attempt."
		testing.equal(jobs.failed(mails), arrays.of((id = 1, value = #Some("poison"), error = error)))
	})
}

a_handler_can_ask_about_its_attempt = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "first")
		_ = jobs.add(mails, "second")
		seen = queues.unbounded[(String, Int, Int)]()
		// The first attempt at each job fails.
		note = (mail : String) <- (attempt : jobs.#Attempt) {
			seen.offer((mail, attempt.job, attempt.number))
			@if(attempt.number == 1, raise("busy"), ())
		}
		again = schedules.spaced(time.seconds(1))
		testing.equal(jobs.drain(mails, note, retry = again), 2)
		clock.sleep(1000)
		testing.equal(jobs.drain(mails, note, retry = again), 2)
		seen.close()
		testing.equal(queues.drain(seen), arrays.of(("first", 1, 1), ("second", 2, 1), ("first", 1, 2), ("second", 2, 2)))
	})
}

a_failure_that_trying_again_cannot_help_is_kept_at_once = () {
	prepared(() {
		_ = jobs.add(mails, "nobody")
		_ = jobs.add(mails, "later")
		failing = (mail : String) { raise(mail) }
		testing.equal(jobs.drain(mails, failing, again = (why : String) { why == "later" }), 2)
		testing.equal(jobs.waiting(mails), 1)
		testing.equal(arrays.map(jobs.failed(mails), (job) { job.value }), arrays.of(#Some("nobody")))
	})
}

// The data of a job of a schedule: the time at which it is due.
stamp = (due : #Instant) -> String { time.format(due) }

// Runs the jobs that are due, and returns their data.
done = () -> Array[String] {
	seen = queues.unbounded[String]()
	_ = jobs.drain(mails, (mail : String) { seen.offer(mail) })
	seen.close()
	queues.drain(seen)
}

every_time_of_a_schedule_adds_one_job_however_many_programs_add_it = () <- (clock : #Clock) {
	prepared(() {
		quarter = cron.of("*/15 * * * *")
		scopes.run(() {
			_ = tasks.start(() { jobs.every(mails, quarter, stamp) })
			_ = tasks.start(() { jobs.every(mails, quarter, stamp) })
			clock.sleep(2700001)
		})
		testing.equal(done(), arrays.of("2000-01-01T00:15:00Z", "2000-01-01T00:30:00Z", "2000-01-01T00:45:00Z"))
	})
}

times_that_pass_while_no_program_runs_are_made_up_for_once = () <- (clock : #Clock) {
	prepared(() {
		quarter = cron.of("*/15 * * * *")
		scopes.run(() {
			_ = tasks.start(() { jobs.every(mails, quarter, stamp) })
			clock.sleep(960000)
		})
		testing.equal(done(), arrays.of("2000-01-01T00:15:00Z"))
		clock.sleep(3600000)
		scopes.run(() {
			_ = tasks.start(() { jobs.every(mails, quarter, stamp) })
			clock.sleep(1000)
		})
		testing.equal(done(), arrays.of("2000-01-01T01:15:00Z"))
	})
}
