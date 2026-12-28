// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Jobs: work that a database keeps until it is done, so that it happens even if the program stops:
//
//     mails = jobs.queue("mail", @schemas.of[(to = String, text = String)]())
//
//     sign_up = (name : String) {
//         jobs.add(mails, (to = name, text = "Welcome!"))
//     }
//
//     main = () {
//         sqlite.open("shop.db", () {
//             jobs.prepare()
//             jobs.work(mails, deliver, workers = 4)
//         })
//     }
//
// 'add' is a part of the transaction in which it is called, so a job exists only if the changes that it belongs to are
// kept. Workers of any number of programs share a queue: a job is with one of them at a time, for as long as its lease,
// which the worker renews while it works. If the worker disappears, the job is due again when the lease is over, so a
// job can be done more than once, but it is not lost: a handler whose effects are not to happen twice can tell them
// apart by the number of the job, which '#Attempt' has. A job that fails is done again later, as 'retry' says, unless
// 'again' finds that trying would not help. After its last attempt it is kept as failed.
//
// 'every' adds a job at the times of a schedule, such as every night, once however many programs do it:
//
//     jobs.every(reports, "daily", cron.of("0 6 * * *"), (due) { time.format(due, "yyyy-MM-dd") }, zone = "Europe/Berlin")
//
// A job can take steps, so that what has run to its end is not run again when the job is, and it can wait for days:
//
//     onboard = (member : (name = String)) <- (steps : jobs.#Steps) {
//         steps.run("welcome", () { send_welcome(member) })
//         steps.sleep("a week", time.days(7))
//         steps.run("tips", () { send_tips(member) })
//     }
//
// The names of the steps tell them apart, so each step of a job has its own, and the code between them runs again each
// time. A step that only changes the database happens exactly once if it runs in a transaction, which also keeps its
// result: a worker whose lease is lost meanwhile, so that another has taken the job, keeps none of it.

(
	std/collections/arrays,
	(#Set) = std/collections/sets,
	std/concurrency/schedules,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(if, not, show) = std/core,
	std/data/json,
	std/data/math,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
	(#Sql, #Violation, SqlError) = std/sql,
	std/sql/orm,
	(#Clock) = std/system/clock,
	std/system/cron,
	(#Log) = std/system/log,
	(#Instant) = std/system/time,
)

(
	#Queue(..),
	#Attempt(..),
	#Steps(..),
	queue,
	prepare,
	add,
	work,
	drain,
	every,
	waiting,
	failed,
	retry_failed,
)

// A #Queue is a queue of jobs: its name in the table, and the schema of the data of its jobs.
#Queue = [A](name = String, schema = schemas.#Schema[A])

// An #Attempt says which job a handler does, and which attempt at it this is.
#Attempt = (
	// job is the number of the job, which is the same on every attempt.
	job = Int,
	// number is 1 on the first attempt.
	number = Int,
)

// #Steps takes the steps of the job that a handler does. Each step of a job has its own name: a name that is used
// twice panics.
#Steps = (
	// run runs 'step' unless it has run to its end in this job before.
	run = [E, N](name : String, step : () <- (..N, #Fail[E]) -> ()) <- (..N, #Fail[E]) -> (),
	// keep is as 'run', for a step with a result, which is kept as the schema writes it, and returned when the step has
	// run before.
	keep = [A, E, N](name : String, schema : schemas.#Schema[A], step : () <- (..N, #Fail[E]) -> A) <- (..N, #Fail[E]) -> A,
	// sleep waits this long before the job goes on. The job is put back, so no worker waits for it, also across
	// restarts. The wait ends the attempt, so of waits that run at the same time, only the first is kept, and the
	// others start anew.
	sleep = (name : String, duration : time.#Duration) -> (),
)

// What ends an attempt that no handler can catch: a wait, a step whose result cannot be read, a job that another worker
// has taken, a handler that ends as a cancelled task does, and a database that fails.
AttemptError = #Sleeping | #InvalidResult | #Taken | #Interrupted | SqlError

#Sleeping = (name = String, until = #Instant)

#InvalidResult = (message = String)

#Taken = ()

#Interrupted = ()

// The most characters of the name of a queue, and of that of a schedule.
longest_name = 100

jobs = @orm.table(
	"i_jobs",
	(
		queue    = schemas.string |> schemas.max_length(longest_name),
		key      = schemas.optional(schemas.string |> schemas.max_length(200)),
		data     = schemas.string,
		attempts = schemas.int,
		due      = time.schema,
		failed   = schemas.bool,
		error    = schemas.optional(schemas.string),
	),
	key = "id",
)

// The results of the steps of the jobs that are not over.
kept_steps = @orm.table(
	"i_steps",
	(job = schemas.int, name = schemas.string |> schemas.max_length(200), result = schemas.string),
	key = "id",
)

// Up to which time each schedule of 'every' has added its jobs, in milliseconds.
timetable = @orm.table(
	"i_schedules",
	(
		queue = schemas.string |> schemas.max_length(longest_name),
		name  = schemas.string |> schemas.max_length(longest_name),
		last  = schemas.int,
	),
	key = "id",
)

// The number of the attempt that each job that was taken is on. Only a claim changes it, so that a transaction can lock
// it to keep the job, without meeting the renewals of the lease.
claims = @orm.table("i_claims", (job = schemas.int, number = schemas.int), key = "id")

// queue returns the queue named 'name', whose jobs have the data that 'schema' describes. A name that is empty or
// longer than 100 characters panics.
queue = [A](name : String, schema : schemas.#Schema[A]) -> #Queue[A] {
	require_name("queue", name)
	#Queue(name = name, schema = schema)
}

require_name = (operation : String, name : String) {
	@if(
		name != "" && strings.length(name) <= longest_name,
		(),
		panic("jobs." <> operation <> ": the name has from 1 to " <> show(longest_name) <> " characters."),
	)
}

// The attempts of a job unless said otherwise: ten, waiting 1 s after the first failure, twice as long after each
// further one, and at most 5 minutes.
usual_retry = schedules.exponential(time.seconds(1)) |> schedules.capped(time.minutes(5)) |> schedules.limited(9)

// How long a job is with its worker unless said otherwise.
usual_lease = time.minutes(1)

// prepare creates the tables of the jobs and of the schedules, unless they are there.
prepare = () -> () {
	orm.create(kept_steps.all, orm.unique(kept_steps.job) |> orm.together(kept_steps.name))
	orm.create(timetable.all, orm.unique(timetable.queue) |> orm.together(timetable.name))
	orm.create(claims.all, orm.unique(claims.job))
	orm.create(
		jobs.all,
		orm.index(jobs.queue) |> orm.together(jobs.failed) |> orm.together(jobs.due),
		orm.unique(jobs.queue) |> orm.together(jobs.key),
	)
}

// add adds a job, which is due after 'delay', and reports whether it was added: with a 'key', it is not if a job of the
// queue with this key waits, is being done, or has failed. Called in a transaction, it is a part of it.
add = [A](
	queue : #Queue[A],
	value : A,
	key   : String = "",
	delay : time.#Duration = time.milliseconds(0),
) <- (db : #Sql) -> Bool {
	row = (
		queue    = queue.name,
		key      = @if(key == "", #None(), #Some(key)),
		data     = json.stringify(schemas.encode(queue.schema, value)),
		attempts = 0,
		due      = time.add(time.now(), delay),
		failed   = #False(),
		error    = #None(),
	)
	// A transaction, or a part of the one of the caller, so that the violation undoes only this insert.
	catch(() { db.transaction(() { orm.insert(jobs.all, row) }) })
	|> (#Ok(_)) { #True() }
	 & (#Error(#Violation(constraint = "unique", ..))) { #False() }
	 & (#Error(failure)) { raise(failure) }
}

// work does the jobs of the queue with 'process', at most 'workers' at once, until the task is cancelled. A job that
// fails is done again later, as 'retry' says, unless 'again' reports that trying would not help. A job that is being
// done when the task is cancelled is due again at once, and this attempt does not count. A job is with its worker for
// 'lease' at a time, which the worker renews while it works. A database that cannot be reached is tried again after
// 'poll', which is also how long an idle worker waits before it looks again. With more than one worker, 'process' and
// 'again' are called from several tasks at once.
work = [A, E, N, M](
	queue   : #Queue[A],
	process : (A) <- (..N, #Attempt, #Steps, #Fail[E]) -> (),
	workers : Int = 1,
	retry   : schedules.Schedule[(..M)] = usual_retry,
	again   : (E) <- (..N) -> Bool = (_ : E) { #True() },
	lease   : time.#Duration = usual_lease,
	poll    : time.#Duration = time.seconds(1),
) <- (_ : #Sql, _ : #Clock, log : #Log) -> () {
	_ = tasks.replicate(workers, () {
		serve = () -> () {
			take_one(queue, process, retry, again, lease)
			|> (#Ok(has_run)) { @if(has_run, (), time.sleep(poll)) }
			 & (#Error(failure : SqlError)) {
				log.warn("jobs cannot be taken", queue = queue.name, error = show(failure))
				time.sleep(poll)
			 }
			serve()
		}
		serve()
	})
	()
}

// drain does the jobs that are due, one after the other, and returns how many it has done, such as in a test. A job
// that fails is put back as by 'work', with the same 'retry' and 'again'.
drain = [A, E, N, M](
	queue   : #Queue[A],
	process : (A) <- (..N, #Attempt, #Steps, #Fail[E]) -> (),
	retry   : schedules.Schedule[(..M)] = usual_retry,
	again   : (E) <- (..N) -> Bool = (_ : E) { #True() },
) <- (_ : #Sql, _ : #Clock, _ : #Log, _ : #Fail[SqlError]) -> Int {
	drain_from(queue, process, retry, again, done = 0)
}

drain_from = [A, E, N, M](
	queue   : #Queue[A],
	process : (A) <- (..N, #Attempt, #Steps, #Fail[E]) -> (),
	retry   : schedules.Schedule[(..M)],
	again   : (E) <- (..N) -> Bool,
	done    : Int,
) <- (_ : #Sql, _ : #Clock, _ : #Log, _ : #Fail[SqlError]) -> Int {
	take_one(queue, process, retry, again, usual_lease)
	|> (#Ok(has_run)) { @if(has_run, drain_from(queue, process, retry, again, done + 1), done) }
	 & (#Error(failure : SqlError)) { raise(failure) }
}

// every adds a job to the queue at every time of the schedule in the zone, once however many programs do this, until it
// is cancelled. 'name' tells the schedules of a queue apart: one goes on from the last time at which a job was added
// under its name, also when its times or its zone have changed. A name that is empty or longer than 100 characters
// panics. 'value' makes the data of the job from the time at which it is due. Times that pass while no program runs are
// made up for once, with the latest of them. A 'value' that fails, or a database that does, is logged and tried again
// after a second.
every = [A, E, N](
	queue    : #Queue[A],
	name     : String,
	schedule : cron.#Cron,
	value    : (#Instant) <- (..N, #Fail[E]) -> A,
	zone     : String = "UTC",
) <- (_ : #Sql, clock : #Clock, log : #Log) -> Never {
	require_name("every", name)
	pause = catch(() { tick(queue, name, schedule, value, zone) })
		|> (#Ok(due)) { time.milliseconds(math.max(0, due.milliseconds - clock.now())) }
		 & (#Error(failure)) {
			log.warn("a job cannot be scheduled", queue = queue.name, name = name, error = show(failure))
			time.seconds(1)
		 }
	time.sleep(pause)
	every(queue, name, schedule, value, zone = zone)
}

// waiting returns the number of jobs of the queue that wait or are being done.
waiting = [A](queue : #Queue[A]) -> Int {
	orm.from(jobs.all)
	|> orm.where(orm.all_of(orm.eq(jobs.queue, queue.name), orm.eq(jobs.failed, #False())))
	|> orm.count
}

// failed returns the jobs of the queue that have failed for good, in the order in which they were added, with their
// data, if it can be read, and why they failed.
failed = [A](queue : #Queue[A]) -> Array[(id = Int, value = Option[A], error = String)] {
	rows = orm.from(jobs.all)
		|> orm.where(orm.all_of(orm.eq(jobs.queue, queue.name), orm.eq(jobs.failed, #True())))
		|> orm.order_by(orm.asc(jobs.id))
		|> orm.all
	arrays.map(rows, (row) {
		value = results.to_option(read(queue.schema, row.data))
		(id = row.id, value = value, error = options.default_value(row.error, ""))
	})
}

// retry_failed puts the failed job with the number 'id' back into the queue, due now with all its attempts, and reports
// whether there was one.
retry_failed = [A](queue : #Queue[A], id : Int) -> Bool {
	failed_one = orm.all_of(orm.eq(jobs.id, id), orm.eq(jobs.queue, queue.name), orm.eq(jobs.failed, #True()))
	changed = orm.from(jobs.all)
		|> orm.where(failed_one)
		|> orm.update(orm.set(jobs.failed, #False()), orm.set(jobs.attempts, 0), orm.set(jobs.due, time.now()))
	changed > 0
}

// ---- A job ----

Job = (id = Int, data = String, attempts = Int)

--- csharp pure

using System;
using System.Threading.Tasks;
using I.Runtime;

// Whether the task was told to stop, which tells an end that was asked for from a panic.
public static bool IsStopped() => Fiber.Current.IsCancelled;

// What 'body' returns, or nothing if it ends as a cancelled task does although its task was not told to stop, because
// it joined a task that was cancelled, or .NET ended a call of its own this way, such as at a time limit.
public static async ValueTask<Option<A>> RunToEnd<A>(Func<ValueTask<A>> body)
{
    try { return new Some<A>(await body()); }
    catch (OperationCanceledException) when (!Fiber.Current.IsCancelled) { return new None(); }
}

--- i
read = [A](schema : schemas.#Schema[A], text : String) -> Result[A, String] {
	catch(() { schemas.validate(schema, json.parse(text)) })
	|> (#Ok(#Ok(value))) { #Ok(value) }
	 & (#Ok(#Error(issues))) { #Error(schemas.report(issues)) }
	 & (#Error(_ : json.#InvalidJson)) { #Error("The data is not JSON.") }
}

// Takes a job that is due, if there is one, and does it, and reports whether there was one. A task cannot be cancelled
// between the two, so a job that the database has given to it is done or given back. A database that fails to give a
// job is the result, and not a failure, so that 'work' does not take what a handler or 'again' raises for it.
take_one = [A, E, N, M](
	queue   : #Queue[A],
	process : (A) <- (..N, #Attempt, #Steps, #Fail[E]) -> (),
	retry   : schedules.Schedule[(..M)],
	again   : (E) <- (..N) -> Bool,
	lease   : time.#Duration,
) <- (_ : #Sql, _ : #Clock, _ : #Log) -> Result[Bool, SqlError] {
	scopes.uncancellable(() {
		catch(() { claim(queue, lease) })
		|> (#Ok(#Some(job))) {
			handle(queue, job, process, retry, again, lease)
			#Ok(#True())
		}
		 & (#Ok(#None())) { #Ok(#False()) }
		 & (#Error(failure : SqlError)) { #Error(failure) }
	})
}

// Takes the job that has been due for longest, for as long as 'lease' says. Workers that ask at the same time skip the
// jobs of each other. A stop ends a claim that waits, such as for the transaction of an attempt that has lost its
// lease, and undoes it, but not one that is being committed, or a job could stay taken by nobody.
claim = [A](queue : #Queue[A], lease : time.#Duration) <- (db : #Sql) -> Option[Job] {
	db.transaction(() {
		scopes.cancellable(() {
			orm.from(jobs.all)
			|> orm.where(orm.all_of(orm.eq(jobs.queue, queue.name), orm.eq(jobs.failed, #False()), orm.le(jobs.due, time.now())))
			|> orm.order_by(orm.asc(jobs.due))
			|> orm.order_by(orm.asc(jobs.id))
			|> orm.locked(others = "skip")
			|> orm.first
			|> options.map((row) {
				attempts = row.attempts + 1
				change(row.id, row.attempts, orm.set(jobs.attempts, attempts), orm.set(jobs.due, time.add(time.now(), lease)))
				orm.upsert(claims.all, (job = row.id, number = attempts), by = orm.unique(claims.job))
				(id = row.id, data = row.data, attempts = attempts)
			})
		})
	})
}

// Does a job while its lease is renewed, and records how it has ended. A worker that stops without recording it,
// because the program panics or ends, leaves the job to the next one when the lease is over, with the attempt counted,
// so that a job that always stops the program fails in the end.
handle = [A, E, N, M](
	queue   : #Queue[A],
	job     : Job,
	process : (A) <- (..N, #Attempt, #Steps, #Fail[E]) -> (),
	retry   : schedules.Schedule[(..M)],
	again   : (E) <- (..N) -> Bool,
	lease   : time.#Duration,
) <- (_ : #Sql, _ : #Clock, log : #Log) -> () {
	exhausted = job.attempts > 1 && options.is_none(retry(job.attempts - 2))
	states.cell[Bool, _](#False(), (is_settled, settle, _) {
		scopes.ensure(
			() {
				(exhausted, read(queue.schema, job.data))
				|> ((#True(), _)) {
					log.error("a job has failed for good", queue = queue.name, id = job.id, error = "The worker stopped.")
					record(job, () { give_up(job.id, job.attempts, "The worker stopped during the last attempt.") })
				}
				 & ((#False(), #Error(issues))) {
					log.error("a job cannot be read", queue = queue.name, id = job.id, error = issues)
					record(job, () { give_up(job.id, job.attempts, issues) })
				 }
				 & ((#False(), #Ok(value))) { attempt(queue.name, job, value, process, retry, again, lease) }
				settle(#True())
			},
			// A job that its worker is told to stop doing is due again at once, and the attempt does not count.
			() {
				@if(
					is_stopped() && not(is_settled()),
					record(job, () {
						change(job.id, job.attempts, orm.set(jobs.attempts, job.attempts - 1), orm.set(jobs.due, time.now()))
					}),
					(),
				)
			},
		)
	})
}

// Runs the handler with the data of a job, and records how this attempt has ended.
attempt = [A, E, N, M](
	queue   : String,
	job     : Job,
	value   : A,
	process : (A) <- (..N, #Attempt, #Steps, #Fail[E]) -> (),
	retry   : schedules.Schedule[(..M)],
	again   : (E) <- (..N) -> Bool,
	lease   : time.#Duration,
) <- (_ : #Sql, _ : #Clock, log : #Log) -> () {
	outcome = catch(() <- (stop : #Fail[AttemptError]) {
		catch(() {
			scopes.cancellable(() {
				run_to_end(() {
					tasks.race_first(arrays.of(
						() { with_steps(job, stop, () { process(value) <- (#Attempt(job = job.id, number = job.attempts)) }) },
						() { renew(job, lease) },
					))
				})
				|> (#Some(_)) { () }
				 & (#None()) { stop.raise(#Interrupted()) }
			})
		})
	})
	outcome
	|> (#Ok(#Ok(_))) { record(job, () { finish(job) }) }
	 & (#Ok(#Error(failure))) { fail_attempt(queue, job, retry, show(failure), is_worth_retrying = again(failure)) }
	 & (#Error(#Sleeping(name, until))) { suspend(job, name, until) }
	 & (#Error(#InvalidResult(message))) { fail_attempt(queue, job, retry, message) }
	 & (#Error(#Taken())) { log.warn("another worker has taken a job", queue = queue, id = job.id) }
	 & (#Error(#Interrupted())) {
		message = "The handler ended as a cancelled task does, such as by joining one that was cancelled."
		fail_attempt(queue, job, retry, message)
	 }
	 & (#Error(failure : SqlError)) { fail_attempt(queue, job, retry, show(failure)) }
}

// Puts a job that waits back until it is time to wake it. The time is kept here, outside the transactions of the
// handler, which the wait has undone. The wait is no attempt that failed.
suspend = (job : Job, name : String, until : #Instant) <- (db : #Sql, _ : #Log) -> () {
	record(job, () {
		db.transaction(() {
			@if(
				remember(job, name, show(until.milliseconds)),
				change(job.id, job.attempts, orm.set(jobs.attempts, job.attempts - 1), orm.set(jobs.due, until)),
				(),
			)
		})
	})
}

// Puts a job whose attempt has failed back for the next one, or keeps it as failed after the last.
fail_attempt = [M](
	queue             : String,
	job               : Job,
	retry             : schedules.Schedule[(..M)],
	message           : String,
	is_worth_retrying : Bool = #True(),
) <- (_ : #Sql, _ : #Clock, log : #Log) -> () {
	next = @if(is_worth_retrying, retry(job.attempts - 1), #None())
	next
	|> (#Some(pause)) {
		log.warn("a job failed", queue = queue, id = job.id, attempt = job.attempts, error = message)
		due = time.add(time.now(), pause)
		record(job, () { change(job.id, job.attempts, orm.set(jobs.due, due), orm.set(jobs.error, #Some(message))) })
	}
	 & (#None()) {
		log.error("a job has failed for good", queue = queue, id = job.id, error = message)
		record(job, () { give_up(job.id, job.attempts, message) })
	 }
}

// Runs a job with its steps. A step is known by its name, and its result is kept until the job is done.
with_steps = [A, N](job : Job, stop : #Fail[AttemptError], body : () <- (..N, #Steps) -> A) <- (
	db    : #Sql,
	clock : #Clock,
) -> A {
	// The names of the steps that this attempt has done. A step that fails can be done again under its name.
	states.cell[#Set[String], _](sets.empty(), (done_names, _, update_done) {
		require_new = (operation : String, name : String) {
			@if(
				sets.contains(done_names(), name),
				panic("jobs." <> operation <> ": two steps of a job have the name '" <> name <> "'."),
				(),
			)
		}
		mark_done = (name : String) {
			_ = update_done((names) { sets.add(names, name) })
			()
		}
		// Keeps the result of a step. If another worker has taken the job, the attempt ends here, and with it the
		// transaction that the step ran in, if there is one.
		save = (name : String, result : String) {
			@if(guard(stop, db, () { remember(job, name, result) }), (), stop.raise(#Taken()))
		}
		run = [E, M](name : String, step : () <- (..M, #Fail[E]) -> ()) -> () {
			require_new("run", name)
			guard(stop, db, () { result_of(job.id, name) })
			|> (#Some(_)) { () }
			 & (#None()) {
				step()
				save(name, "null")
			 }
			mark_done(name)
		}
		keep = [B, E, M](name : String, schema : schemas.#Schema[B], step : () <- (..M, #Fail[E]) -> B) -> B {
			require_new("keep", name)
			text = guard(stop, db, () { result_of(job.id, name) })
				|> (#Some(kept)) { kept }
				 & (#None()) {
					made = json.stringify(schemas.encode(schema, step()))
					save(name, made)
					made
				 }
			read(schema, text)
			|> (#Ok(value)) {
				mark_done(name)
				value
			}
			 & (#Error(why)) {
				stop.raise(#InvalidResult(message = "The result of the step '" <> name <> "' cannot be read: " <> why))
			 }
		}
		sleep = (name : String, duration : time.#Duration) -> () {
			require_new("sleep", name)
			until = guard(stop, db, () { result_of(job.id, name) })
				|> (#Some(kept)) { options.default_value(strings.parse_int(kept), 0) }
				 & (#None()) { clock.now() + duration.milliseconds }
			@if(clock.now() >= until, mark_done(name), stop.raise(#Sleeping(name = name, until = #Instant(milliseconds = until))))
		}
		body() <- (#Steps(run = run, keep = keep, sleep = sleep))
	})
}

// What reads or writes the steps of a job. A database that fails ends the attempt, which the handler cannot catch.
guard = [A](stop : #Fail[AttemptError], db : #Sql, body : () <- (#Sql, #Fail[SqlError]) -> A) -> A {
	catch(() { body() <- (db) })
	|> (#Ok(value)) { value }
	 & (#Error(failure : SqlError)) { stop.raise(failure) }
}

result_of = (job : Int, name : String) -> Option[String] {
	orm.from(kept_steps.all)
	|> orm.where(orm.all_of(orm.eq(kept_steps.job, job), orm.eq(kept_steps.name, name)))
	|> orm.first
	|> options.map((row) { row.result })
}

// Keeps the result of a step, and reports whether the job is still that of this attempt. The lock keeps other workers
// from taking it until the transaction that the step runs in ends.
remember = (job : Job, name : String, result : String) <- (db : #Sql) -> Bool {
	db.transaction(() {
		is_held = orm.from(claims.all)
			|> orm.where(orm.all_of(orm.eq(claims.job, job.id), orm.eq(claims.number, job.attempts)))
			|> orm.locked()
			|> orm.first
			|> options.is_some
		@if(is_held, {
			// A step that is kept already, such as a wait that is not over, stays as it is.
			catch(() { db.transaction(() { orm.insert(kept_steps.all, (job = job.id, name = name, result = result)) }) })
			|> (#Ok(_)) { () }
			 & (#Error(#Violation(constraint = "unique", ..))) { () }
			 & (#Error(failure)) { raise(failure) }
		}, ())
		is_held
	})
}

// Changes what is known of a job. A database that cannot be reached leaves it to the next worker when the lease is
// over.
record = [N](job : Job, save : () <- (..N, #Fail[SqlError]) -> ()) <- (log : #Log) -> () {
	catch(save)
	|> (#Ok(_)) { () }
	 & (#Error(failure : SqlError)) { log.warn("a job could not be recorded", id = job.id, error = show(failure)) }
}

// Renews the lease of a job until the task is cancelled, three times in each lease.
renew = (job : Job, lease : time.#Duration) <- (_ : #Sql, _ : #Clock, _ : #Log) -> () {
	time.sleep(time.milliseconds(math.max(lease.milliseconds / 3, 1)))
	record(job, () { change(job.id, job.attempts, orm.set(jobs.due, time.add(time.now(), lease))) })
	renew(job, lease)
}

// Removes a job that is done, with the results of its steps, unless another worker has taken it since.
finish = (job : Job) <- (db : #Sql) {
	db.transaction(() {
		removed = orm.from(jobs.all) |> orm.where(this_attempt(job.id, job.attempts)) |> orm.delete
		@if(removed > 0, {
			_ = orm.from(kept_steps.all) |> orm.where(orm.eq(kept_steps.job, job.id)) |> orm.delete
			_ = orm.from(claims.all) |> orm.where(orm.eq(claims.job, job.id)) |> orm.delete
			()
		}, ())
	})
}

give_up = (id : Int, attempts : Int, message : String) {
	change(id, attempts, orm.set(jobs.failed, #True()), orm.set(jobs.error, #Some(message)))
}

// Changes a job, unless another worker has taken it since, because this one took longer than its lease.
change = (id : Int, attempts : Int, ..changes : orm.#Change) {
	_ = orm.from(jobs.all) |> orm.where(this_attempt(id, attempts)) |> orm.update(..changes)
	()
}

this_attempt = (id : Int, attempts : Int) { orm.all_of(orm.eq(jobs.id, id), orm.eq(jobs.attempts, attempts)) }

// Adds the job of the latest time of the schedule that has come since the one before, unless another program has, and
// returns the next time.
tick = [A, E, N](
	queue    : #Queue[A],
	name     : String,
	schedule : cron.#Cron,
	value    : (#Instant) <- (..N, #Fail[E]) -> A,
	zone     : String,
) <- (db : #Sql) -> #Instant {
	row = orm.all_of(orm.eq(timetable.queue, queue.name), orm.eq(timetable.name, name))
	db.transaction(() {
		now = time.now()
		orm.from(timetable.all)
		|> orm.where(row)
		|> orm.first
		|> (#None()) {
			// A schedule that is new has its first job at its next time.
			start_following(queue.name, name, now.milliseconds)
			cron.next(schedule, now, zone)
		}
		 & (#Some(entry)) {
			due = cron.next(schedule, #Instant(milliseconds = entry.last), zone)
			@if(due.milliseconds > now.milliseconds, due, {
				latest = latest_time(schedule, due, now, zone, back = 60000)
				// Only one program changes the row from what it was.
				changed = orm.from(timetable.all)
					|> orm.where(orm.all_of(row, orm.eq(timetable.last, entry.last)))
					|> orm.update(orm.set(timetable.last, latest.milliseconds))
				@if(changed == 1, {
					_ = add(queue, value(latest))
					()
				}, ())
				cron.next(schedule, latest, zone)
			})
		 }
	})
}

start_following = (queue : String, name : String, last : Int) <- (db : #Sql) {
	// Another program can be first, which the unique name of the schedule tells.
	catch(() { db.transaction(() { orm.insert(timetable.all, (queue = queue, name = name, last = last)) }) })
	|> (#Ok(_)) { () }
	 & (#Error(#Violation(constraint = "unique", ..))) { () }
	 & (#Error(failure)) { raise(failure) }
}

// The latest time of the schedule that has come by 'now', of which 'earlier' is one. It looks 'back' milliseconds
// before 'now', and further if there was none, so that a long pause costs as little as a short one.
latest_time = (schedule : cron.#Cron, earlier : #Instant, now : #Instant, zone : String, back : Int) -> #Instant {
	from = now.milliseconds - back
	@if(from <= earlier.milliseconds, walk_to(schedule, earlier, now, zone), {
		following = cron.next(schedule, #Instant(milliseconds = from), zone)
		@if(
			following.milliseconds <= now.milliseconds,
			walk_to(schedule, following, now, zone),
			latest_time(schedule, earlier, now, zone, back = back * 60),
		)
	})
}

// The latest time of the schedule that has come by 'now', from 'earlier', which has.
walk_to = (schedule : cron.#Cron, earlier : #Instant, now : #Instant, zone : String) -> #Instant {
	following = cron.next(schedule, earlier, zone)
	@if(following.milliseconds <= now.milliseconds, walk_to(schedule, following, now, zone), earlier)
}
