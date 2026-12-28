// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/queues,
	std/concurrency/schedules,
	std/concurrency/scopes,
	(#State) = std/concurrency/states,
	std/concurrency/tasks,
	(if, not) = std/core,
	std/data/schemas,
	std/data/strings,
	(raise) = std/failures,
	std/jobs,
	(#None, #Some) = std/options,
	(#Sql, SqlError) = std/sql,
	std/sql/sqlite,
	(#Clock) = std/system/clock,
	std/system/cron,
	(#Instant) = std/system/time,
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
	again_can_need_what_the_caller_provides,
	every_time_of_a_schedule_adds_one_job_however_many_programs_add_it,
	times_that_pass_while_no_program_runs_are_made_up_for_once,
	schedules_of_a_queue_with_other_names_are_apart,
	after_a_long_pause_the_latest_time_is_made_up_for,
	a_schedule_tries_again_when_the_data_cannot_be_made,
	a_step_that_has_run_is_not_run_again,
	a_kept_result_is_the_same_on_every_attempt,
	a_job_waits_without_a_worker_and_without_using_an_attempt,
	a_job_that_is_put_back_goes_on_where_it_failed,
	a_step_name_is_used_once_in_a_job,
	a_step_in_a_transaction_happens_with_it,
	a_result_that_cannot_be_read_fails_the_job,
	a_handler_can_try_a_step_again,
	a_wait_inside_a_transaction_ends,
	a_step_of_a_job_that_another_worker_has_taken_changes_nothing,
	a_handler_that_ends_as_a_cancelled_task_does_fails_the_attempt,
	a_worker_that_is_stopped_while_it_takes_a_job_gives_it_back,
	a_stop_ends_a_claim_that_waits,
)

mails = jobs.queue("mail", schemas.string)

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
		testing.check(jobs.add(mails, "hello"), "The job was not added.")
		testing.equal(jobs.backlog(mails), 1)
		testing.equal(jobs.drain(mails, seen.offer), 1)
		testing.equal(jobs.drain(mails, seen.offer), 0)
		testing.equal(jobs.backlog(mails), 0)
		seen.close()
		testing.equal(queues.drain(seen), arrays.of("hello"))
	})
}

a_job_is_part_of_the_transaction_that_adds_it = () {
	prepared(() <- (db : #Sql) {
		testing.equal(
			testing.raises(() {
				db.transaction(() {
					_ = jobs.add(mails, "lost")
					raise("no")
				})
			}),
			"no",
		)
		testing.equal(jobs.backlog(mails), 0)
	})
}

jobs_are_done_when_they_are_due = () <- (clock : #Clock) {
	prepared(() {
		seen = queues.unbounded[String]()
		_ = jobs.add(mails, "later", delay = time.seconds(60))
		_ = jobs.add(mails, "now")
		testing.equal(jobs.drain(mails, seen.offer), 1)
		clock.sleep(59999)
		testing.equal(jobs.drain(mails, seen.offer), 0)
		clock.sleep(1)
		testing.equal(jobs.drain(mails, seen.offer), 1)
		seen.close()
		testing.equal(queues.drain(seen), arrays.of("now", "later"))
	})
}

a_key_adds_a_job_once = () {
	prepared(() {
		testing.check(jobs.add(mails, "a", key = "welcome 1"), "The first job with the key was not added.")
		testing.check(not(jobs.add(mails, "b", key = "welcome 1")), "A second job with the key was added.")
		testing.equal(jobs.backlog(mails), 1)
		// A job that is being done keeps its key.
		added = queues.unbounded[Bool]()
		testing.equal(jobs.drain(mails, (_ : String) { added.offer(jobs.add(mails, "d", key = "welcome 1")) }), 1)
		added.close()
		testing.equal(queues.drain(added), arrays.of(#False()))
		testing.check(jobs.add(mails, "c", key = "welcome 1"), "The key of a job that is done was not free.")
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
		testing.equal(jobs.backlog(mails), 0)
		testing.equal(jobs.failures(mails), arrays.of((id = 1, value = #Some("hello"), error = "\"busy\"")))
		testing.check(jobs.retry_failed(mails, 1), "The failed job was not put back.")
		testing.check(not(jobs.retry_failed(mails, 1)), "A job that has not failed was put back.")
		testing.equal(jobs.drain(mails, (_ : String) { () }), 1)
		testing.equal(jobs.backlog(mails), 0)
		testing.equal(jobs.failures(mails), arrays.of())
	})
}

a_job_that_cannot_be_read_fails = () {
	prepared(() {
		_ = jobs.add(mails, "seven")
		numbers = jobs.queue("mail", schemas.int)
		testing.equal(jobs.drain(numbers, (_ : Int) { () }), 1)
		testing.equal(
			jobs.failures(numbers),
			arrays.of((id = 1, value = #None(), error = "$: Expected an integer, but found a string.")),
		)
	})
}

workers_do_what_is_added_while_they_run = () <- (clock : #Clock) {
	prepared(() {
		seen = queues.unbounded[String]()
		scopes.run(() {
			_ = tasks.start(() { jobs.work(mails, seen.offer, workers = 2) })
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
		(_, runs) = states.run(0, () <- (count : #State[Int]) {
			scopes.run(() {
				_ = tasks.start(() {
					jobs.work(mails, (_ : String) {
						_ = count.update((before) { before + 1 })
						clock.sleep(180000)
					}, workers = 2)
				})
				clock.sleep(185000)
			})
		})
		testing.equal(runs, 1)
		testing.equal(jobs.backlog(mails), 0)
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
		testing.equal(jobs.backlog(mails), 0)
		testing.equal(jobs.failures(mails), arrays.of())
	})
}

a_worker_that_is_gone_leaves_its_job_until_the_lease_is_over = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "hello")
		testing.equal(testing.panics(() { jobs.drain(mails, (_ : String) { panic("gone") }) }), "gone")
		testing.equal(jobs.drain(mails, (_ : String) { () }), 0)
		clock.sleep(60000)
		testing.equal(jobs.drain(mails, (_ : String) { () }), 1)
		testing.equal(jobs.backlog(mails), 0)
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
		testing.equal(jobs.failures(mails), arrays.of((id = 1, value = #Some("poison"), error = error)))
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
		after_a_second = schedules.spaced(time.seconds(1))
		testing.equal(jobs.drain(mails, note, retry = after_a_second), 2)
		clock.sleep(1000)
		testing.equal(jobs.drain(mails, note, retry = after_a_second), 2)
		seen.close()
		testing.equal(queues.drain(seen), arrays.of(("first", 1, 1), ("second", 2, 1), ("first", 1, 2), ("second", 2, 2)))
	})
}

a_failure_that_trying_again_cannot_help_is_kept_at_once = () {
	prepared(() {
		_ = jobs.add(mails, "nobody")
		_ = jobs.add(mails, "later")
		testing.equal(jobs.drain(mails, raise, again = (why : String) { why == "later" }), 2)
		testing.equal(jobs.backlog(mails), 1)
		testing.equal(arrays.map(jobs.failures(mails), (job) { job.value }), arrays.of(#Some("nobody")))
	})
}

// #Policy decides which failures are worth another attempt.
#Policy = (is_worth_retrying = (String) -> Bool)

again_can_need_what_the_caller_provides = () <- (clock : #Clock) {
	prepared(() {
		policy = #Policy(is_worth_retrying = (why) { why == "later" })
		again = (why : String) <- (policy : #Policy) { policy.is_worth_retrying(why) }
		_ = jobs.add(mails, "nobody")
		_ = jobs.add(mails, "later")
		testing.equal(jobs.drain(mails, raise, again = again) <- (policy), 2)
		testing.equal(jobs.backlog(mails), 1)
		_ = jobs.add(mails, "nobody")
		scopes.run(() {
			_ = tasks.start(() { jobs.work(mails, raise, again = again) <- (policy) })
			clock.sleep(2000)
		})
		testing.equal(arrays.map(jobs.failures(mails), (job) { job.value }), arrays.of(#Some("nobody"), #Some("nobody")))
	})
}

// Drains the jobs that are due, and returns their data.
drain_mails = () -> Array[String] {
	seen = queues.unbounded[String]()
	_ = jobs.drain(mails, seen.offer)
	seen.close()
	queues.drain(seen)
}

every_time_of_a_schedule_adds_one_job_however_many_programs_add_it = () <- (clock : #Clock) {
	prepared(() {
		quarter = cron.of("*/15 * * * *")
		scopes.run(() {
			_ = tasks.start(() { jobs.every(mails, "quarterly", quarter, time.format) })
			_ = tasks.start(() { jobs.every(mails, "quarterly", quarter, time.format) })
			clock.sleep(2700001)
		})
		testing.equal(drain_mails(), arrays.of("2000-01-01T00:15:00Z", "2000-01-01T00:30:00Z", "2000-01-01T00:45:00Z"))
	})
}

times_that_pass_while_no_program_runs_are_made_up_for_once = () <- (clock : #Clock) {
	prepared(() {
		quarter = cron.of("*/15 * * * *")
		scopes.run(() {
			_ = tasks.start(() { jobs.every(mails, "quarterly", quarter, time.format) })
			clock.sleep(960000)
		})
		testing.equal(drain_mails(), arrays.of("2000-01-01T00:15:00Z"))
		clock.sleep(3600000)
		scopes.run(() {
			_ = tasks.start(() { jobs.every(mails, "quarterly", quarter, time.format) })
			clock.sleep(1000)
		})
		testing.equal(drain_mails(), arrays.of("2000-01-01T01:15:00Z"))
	})
}

schedules_of_a_queue_with_other_names_are_apart = () <- (clock : #Clock) {
	prepared(() {
		quarter = cron.of("*/15 * * * *")
		scopes.run(() {
			_ = tasks.start(() { jobs.every(mails, "sales", quarter, (_ : #Instant) { "sales" }) })
			_ = tasks.start(() { jobs.every(mails, "stock", quarter, (_ : #Instant) { "stock" }) })
			clock.sleep(900001)
		})
		testing.equal(arrays.sort(drain_mails()), arrays.of("sales", "stock"))
	})
}

after_a_long_pause_the_latest_time_is_made_up_for = () <- (clock : #Clock) {
	prepared(() {
		yearly = cron.of("@yearly")
		follow = () { jobs.every(mails, "yearly", yearly, time.format) }
		follow_for_a_second = () {
			scopes.run(() {
				_ = tasks.start(follow)
				clock.sleep(1000)
			})
		}
		follow_for_a_second()
		clock.sleep(1100 * 24 * 3600 * 1000)
		follow_for_a_second()
		testing.equal(drain_mails(), arrays.of("2003-01-01T00:00:00Z"))
	})
}

a_schedule_tries_again_when_the_data_cannot_be_made = () <- (clock : #Clock) {
	prepared(() {
		(_, calls) = states.run(0, () <- (_ : #State[Int]) {
			// The data cannot be made the first time.
			data = (due : #Instant) <- (calls : #State[Int]) {
				@if(calls.update((count) { count + 1 }) == 1, raise("busy"), time.format(due))
			}
			scopes.run(() {
				_ = tasks.start(() { jobs.every(mails, "quarterly", cron.of("*/15 * * * *"), data) })
				clock.sleep(902000)
			})
		})
		testing.equal(calls, 2)
		testing.equal(drain_mails(), arrays.of("2000-01-01T00:15:00Z"))
	})
}

steps_left = () -> Int { options.or_panic(sql.first(schemas.int, "select count(*) from i_steps")) }

a_step_that_has_run_is_not_run_again = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "Ada")
		ran = queues.unbounded[String]()
		note = (_ : String) <- (steps : jobs.#Steps, attempt : jobs.#Attempt) {
			steps.run("first", () { ran.offer("first") })
			steps.run("second", () {
				ran.offer("second")
				@if(attempt.number == 1, raise("busy"), ())
			})
		}
		after_a_second = schedules.spaced(time.seconds(1))
		testing.equal(jobs.drain(mails, note, retry = after_a_second), 1)
		clock.sleep(1000)
		testing.equal(jobs.drain(mails, note, retry = after_a_second), 1)
		ran.close()
		testing.equal(queues.drain(ran), arrays.of("first", "second", "second"))
		testing.equal(jobs.backlog(mails), 0)
		testing.equal(steps_left(), 0)
	})
}

a_kept_result_is_the_same_on_every_attempt = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "Ada")
		seen = queues.unbounded[Int]()
		note = (_ : String) <- (steps : jobs.#Steps, attempt : jobs.#Attempt) {
			seen.offer(steps.keep("number", schemas.int, () { attempt.number * 100 }))
			@if(attempt.number == 1, raise("busy"), ())
		}
		after_a_second = schedules.spaced(time.seconds(1))
		_ = jobs.drain(mails, note, retry = after_a_second)
		clock.sleep(1000)
		_ = jobs.drain(mails, note, retry = after_a_second)
		seen.close()
		testing.equal(queues.drain(seen), arrays.of(100, 100))
	})
}

a_job_waits_without_a_worker_and_without_using_an_attempt = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "Ada")
		ran = queues.unbounded[(String, Int)]()
		onboard = (_ : String) <- (steps : jobs.#Steps, attempt : jobs.#Attempt) {
			steps.run("welcome", () { ran.offer(("welcome", attempt.number)) })
			steps.sleep("a week", time.days(7))
			steps.run("tips", () { ran.offer(("tips", attempt.number)) })
		}
		once = schedules.recurs(0)
		testing.equal(jobs.drain(mails, onboard, retry = once), 1)
		testing.equal(jobs.backlog(mails), 1)
		testing.equal(jobs.drain(mails, onboard, retry = once), 0)
		clock.sleep(time.days(7).milliseconds - 1)
		testing.equal(jobs.drain(mails, onboard, retry = once), 0)
		clock.sleep(1)
		testing.equal(jobs.drain(mails, onboard, retry = once), 1)
		ran.close()
		testing.equal(queues.drain(ran), arrays.of(("welcome", 1), ("tips", 1)))
		testing.equal(jobs.backlog(mails), 0)
		testing.equal(jobs.failures(mails), arrays.of())
		testing.equal(steps_left(), 0)
	})
}

a_job_that_is_put_back_goes_on_where_it_failed = () {
	prepared(() {
		_ = jobs.add(mails, "Ada")
		ran = queues.unbounded[String]()
		states.cell[Bool, _](#True(), (is_broken, set_broken, _) {
			note = (_ : String) <- (steps : jobs.#Steps) {
				steps.run("first", () { ran.offer("first") })
				steps.run("second", () {
					ran.offer("second")
					@if(is_broken(), raise("broken"), ())
				})
			}
			testing.equal(jobs.drain(mails, note, retry = schedules.recurs(0)), 1)
			testing.equal(arrays.length(jobs.failures(mails)), 1)
			set_broken(#False())
			testing.check(jobs.retry_failed(mails, 1), "The failed job was not put back.")
			testing.equal(jobs.drain(mails, note), 1)
		})
		ran.close()
		testing.equal(queues.drain(ran), arrays.of("first", "second", "second"))
		testing.equal(steps_left(), 0)
	})
}

a_step_name_is_used_once_in_a_job = () {
	prepared(() {
		run_twice = (_ : String) <- (steps : jobs.#Steps) {
			steps.run("same", () { () })
			steps.run("same", () { () })
		}
		keep_after_run = (_ : String) <- (steps : jobs.#Steps) {
			steps.run("same", () { () })
			_ = steps.keep("same", schemas.int, () { 1 })
			()
		}
		sleep_after_run = (_ : String) <- (steps : jobs.#Steps) {
			steps.run("same", () { () })
			steps.sleep("same", time.seconds(1))
		}
		// Each panic leaves its job to the worker until its lease is over, so each handler gets a job of its own.
		_ = jobs.add(mails, "Ada")
		testing.equal(
			testing.panics(() { jobs.drain(mails, run_twice) }),
			"jobs.run: two steps of a job have the name 'same'.",
		)
		_ = jobs.add(mails, "Grace")
		testing.equal(
			testing.panics(() { jobs.drain(mails, keep_after_run) }),
			"jobs.keep: two steps of a job have the name 'same'.",
		)
		_ = jobs.add(mails, "Alan")
		testing.equal(
			testing.panics(() { jobs.drain(mails, sleep_after_run) }),
			"jobs.sleep: two steps of a job have the name 'same'.",
		)
	})
}

a_step_in_a_transaction_happens_with_it = () <- (clock : #Clock) {
	prepared(() <- (db : #Sql) {
		db.script("create table charged (amount integer)")
		_ = jobs.add(mails, "Ada")
		charge = (_ : String) <- (steps : jobs.#Steps, attempt : jobs.#Attempt) {
			db.transaction(() {
				steps.run("charge", () {
					_ = sql.execute("insert into charged values (1)")
					()
				})
				@if(attempt.number == 1, raise("the program stops here"), ())
			})
		}
		after_a_second = schedules.spaced(time.seconds(1))
		_ = jobs.drain(mails, charge, retry = after_a_second)
		clock.sleep(1000)
		_ = jobs.drain(mails, charge, retry = after_a_second)
		testing.equal(sql.first(schemas.int, "select count(*) from charged"), #Some(1))
		testing.equal(jobs.backlog(mails), 0)
		testing.equal(jobs.failures(mails), arrays.of())
	})
}

a_result_that_cannot_be_read_fails_the_job = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "Ada")
		keep_answer = (_ : String) <- (steps : jobs.#Steps, attempt : jobs.#Attempt) {
			@if(attempt.number == 1, {
				_ = steps.keep("answer", schemas.string, () { "forty-two" })
				raise("busy")
			}, {
				_ = steps.keep("answer", schemas.int, () { 42 })
				()
			})
		}
		twice = schedules.spaced(time.seconds(1)) |> schedules.limited(1)
		_ = jobs.drain(mails, keep_answer, retry = twice)
		clock.sleep(1000)
		_ = jobs.drain(mails, keep_answer, retry = twice)
		testing.equal(
			arrays.map(jobs.failures(mails), (job) { job.error }),
			arrays.of("The result of the step 'answer' cannot be read: $: Expected an integer, but found a string."),
		)
	})
}

a_handler_can_try_a_step_again = () {
	prepared(() {
		_ = jobs.add(mails, "Ada")
		states.cell[Int, _](0, (tries, _, count_try) {
			flaky = (_ : String) <- (steps : jobs.#Steps) {
				schedules.retry(() {
					steps.run("flaky", () {
						@if(count_try((before) { before + 1 }) < 3, raise("busy"), ())
					})
				}, schedules.recurs(3))
			}
			testing.equal(jobs.drain(mails, flaky, retry = schedules.recurs(0)), 1)
			testing.equal(tries(), 3)
			testing.equal(jobs.backlog(mails), 0)
			testing.equal(jobs.failures(mails), arrays.of())
		})
	})
}

a_wait_inside_a_transaction_ends = () <- (clock : #Clock) {
	prepared(() <- (db : #Sql) {
		_ = jobs.add(mails, "Ada")
		ran = queues.unbounded[String]()
		patient = (_ : String) <- (steps : jobs.#Steps) {
			db.transaction(() {
				steps.sleep("a day", time.days(1))
			})
			ran.offer("done")
		}
		_ = jobs.drain(mails, patient)
		clock.sleep(time.days(1).milliseconds)
		_ = jobs.drain(mails, patient)
		ran.close()
		testing.equal(queues.drain(ran), arrays.of("done"))
		testing.equal(jobs.backlog(mails), 0)
	})
}

// The lease of the first attempt is lost in the middle of its step, so the transaction keeps nothing: as if another
// worker had taken the job, the test gives it the number of the next attempt.
a_step_of_a_job_that_another_worker_has_taken_changes_nothing = () <- (clock : #Clock) {
	prepared(() {
		_ = sql.execute("create table charged (attempt integer)")
		_ = jobs.add(mails, "Ada")
		charge = (_ : String) <- (steps : jobs.#Steps, attempt : jobs.#Attempt, db : #Sql) {
			db.transaction(() {
				steps.run("charge", () {
					_ = sql.execute("insert into charged values (?)", attempt.number)
					@if(attempt.number == 1, {
						_ = sql.execute("update i_claims set number = 2")
						()
					}, ())
				})
			})
		}
		charges = () -> Array[Int] { sql.all(schemas.int, "select attempt from charged") }
		testing.equal(jobs.drain(mails, charge), 1)
		testing.equal(charges(), arrays.of[Int]())
		clock.sleep(60000)
		testing.equal(jobs.drain(mails, charge), 1)
		testing.equal(charges(), arrays.of(2))
		testing.equal(jobs.backlog(mails), 0)
	})
}

a_handler_that_ends_as_a_cancelled_task_does_fails_the_attempt = () <- (clock : #Clock) {
	prepared(() {
		_ = jobs.add(mails, "Ada")
		ran = queues.unbounded[Int]()
		deliver = (_ : String) <- (attempt : jobs.#Attempt) {
			ran.offer(attempt.number)
			// A task that is not needed after all, which the handler then waits for by mistake.
			@if(attempt.number == 1, {
				scopes.run(() {
					lookup = tasks.start(() { clock.sleep(1000) })
					lookup.cancel()
					lookup.join()
				})
			}, ())
		}
		scopes.run(() {
			_ = tasks.start(() { jobs.work(mails, deliver) })
			clock.sleep(5000)
		})
		ran.close()
		testing.equal(queues.drain(ran), arrays.of(1, 2))
		testing.equal(jobs.backlog(mails), 0)
	})
}

a_worker_that_is_stopped_while_it_takes_a_job_gives_it_back = () <- (clock : #Clock) {
	prepared(() <- (db : #Sql) {
		_ = jobs.add(mails, "Ada")
		committed = queues.unbounded[()]()
		// A database that takes a moment after each transaction, so that the worker is stopped just after its claim.
		slow = #Sql(
			..db,
			transaction = [A, N](body : () <- (..N) -> A, isolation : sql.Isolation = sql.#Usual()) <- (_ : #Fail[SqlError]) -> A {
				result = db.transaction(body, isolation)
				committed.offer(())
				clock.sleep(10)
				result
			},
		)
		scopes.run(() {
			worker = tasks.start(() { jobs.work(mails, (_ : String) { () }) <- (slow) })
			_ = committed.take()
			worker.cancel()
		})
		testing.equal(sql.first(schemas.int, "select attempts from i_jobs"), #Some(0))
		testing.equal(jobs.drain(mails, (_ : String) { () }), 1)
	})
}

a_stop_ends_a_claim_that_waits = () <- (_ : #Clock) {
	prepared(() <- (db : #Sql) {
		_ = jobs.add(mails, "Ada")
		waiting = queues.unbounded[()]()
		never = queues.unbounded[()]()
		// A database whose claim waits, as one does for that of an attempt whose transaction still runs.
		stuck = #Sql(
			..db,
			run = (statement : String, values : Array[sql.Value]) <- (_ : #Fail[SqlError]) -> sql.#Answer {
				@if(strings.contains(statement, "i_claims"), {
					waiting.offer(())
					_ = never.take()
					()
				}, ())
				db.run(statement, values)
			},
		)
		scopes.run(() {
			worker = tasks.start(() { jobs.work(mails, (_ : String) { () }) <- (stuck) })
			_ = waiting.take()
			worker.cancel()
		})
		testing.equal(sql.first(schemas.int, "select attempts from i_jobs"), #Some(0))
		testing.equal(jobs.drain(mails, (_ : String) { () }), 1)
	})
}
