// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Jobs: work that a database keeps until it is done, so that it happens even if the program stops:
//
//     mails = jobs.queue("mail", @schema.of[(to = String, text = String)]())
//
//     sign_up = (name : String) {
//         jobs.add(mails, (to = name, text = "Welcome!"))
//     }
//
//     main = () {
//         sqlite.open("shop.db", () {
//             jobs.prepare()
//             jobs.work(mails, (mail) { deliver(mail) }, workers = 4)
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
//     jobs.every(reports, cron.of("0 6 * * *"), (due) { time.format(due, "yyyy-MM-dd") }, zone = "Europe/Berlin")

(
	std/collections/arrays,
	std/concurrency/schedules,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(if, not, show) = std/core,
	std/data/json,
	std/data/math,
	std/data/schema,
	std/data/strings,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Sql, #Violation, SqlError) = std/sql,
	std/sql/orm,
	(#Clock) = std/system/clock,
	std/system/cron,
	(#Log) = std/system/log,
	time = (#Instant) = std/system/time,
)

(
	#Queue(..),
	#Attempt(..),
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

// A queue of jobs: its name in the table, and the schema of the data of its jobs.
#Queue = [A](name = String, schema = schema.#Schema[A])

// What a handler can ask about the job that it does.
#Attempt = (
	// The number of the job, which is the same on every attempt.
	job = Int,
	// 1 on the first attempt.
	number = Int,
)

jobs = @orm.table(
	"i_jobs",
	(
		queue    = schema.string |> schema.max_length(100),
		key      = schema.optional(schema.string |> schema.max_length(200)),
		data     = schema.string,
		attempts = schema.int,
		due      = time.schema,
		failed   = schema.bool,
		error    = schema.optional(schema.string),
	),
	key = "id",
)

// Up to which time each schedule of 'every' has added its jobs, in milliseconds.
timetable = @orm.table(
	"i_schedules",
	(
		queue = schema.string |> schema.max_length(100),
		times = schema.string |> schema.max_length(200),
		zone  = schema.string |> schema.max_length(100),
		last  = schema.int,
	),
	key = "id",
)

// A queue named 'name', whose jobs have the data that 'schema' describes.
queue = [A](name : String, shape : schema.#Schema[A]) -> #Queue[A] {
	@if(name != "" && strings.length(name) <= 100, (), panic("jobs.queue: the name has from 1 to 100 characters."))
	#Queue(name = name, schema = shape)
}

// The attempts of a job unless said otherwise: ten, waiting 1 s after the first failure, twice as long after each
// further one, and at most 5 minutes.
usual = schedules.exponential(time.seconds(1)) |> schedules.capped(time.minutes(5)) |> schedules.limited(9)

// Creates the tables of the jobs and of the schedules, unless they are there.
prepare = () {
	orm.create(timetable.all, orm.unique(timetable.queue) |> orm.together(timetable.times) |> orm.together(timetable.zone))
	orm.create(
		jobs.all,
		orm.index(jobs.queue) |> orm.together(jobs.failed) |> orm.together(jobs.due),
		orm.unique(jobs.queue) |> orm.together(jobs.key),
	)
}

// Adds a job, which is due after 'delay'. With a 'key', it is added unless a job of the queue with this key waits or has
// failed, and the result says whether it was.
add = [A](
	queue : #Queue[A],
	value : A,
	key   : String = "",
	delay : time.#Duration = time.#Duration(milliseconds = 0),
) <- (db : #Sql) -> Bool {
	row = (
		queue    = queue.name,
		key      = @if(key == "", #None(), #Some(key)),
		data     = json.stringify(schema.encode(queue.schema, value)),
		attempts = 0,
		due      = time.add(time.now(), delay),
		failed   = #False(),
		error    = #None(),
	)
	// A transaction, or a part of the one of the caller, so that the violation undoes only this insert.
	catch(() { db.transaction(() { orm.insert(jobs.all, row) }) })
	|> (#Ok(_)) { #True() }
	 & (#Error(failure)) {
		failure |> (#Violation(constraint = "unique", ..)) { #False() } & (other) { raise(other) }
	 }
}

// Does the jobs of the queue with 'process', at most 'workers' at once, until the task is cancelled. A job that is being
// done then is due again at once, and this attempt does not count. A database that cannot be reached is tried again after
// 'poll', which is also how long an idle worker waits before it looks again.
work = [A, E, N, M](
	queue   : #Queue[A],
	process : (A) <- (..N, #Attempt, #Fail[E]) -> (),
	workers : Int = 1,
	retry   : schedules.Schedule[(..M)] = usual,
	again   : (E) -> Bool = (_ : E) { #True() },
	lease   : time.#Duration = time.#Duration(milliseconds = 60000),
	poll    : time.#Duration = time.#Duration(milliseconds = 1000),
) <- (_ : #Sql, _ : #Clock, log : #Log) -> () {
	_ = tasks.replicate(workers, () {
		serve = () -> () {
			step(queue, process, retry, again, lease)
			|> (#Ok(#True())) { () }
			 & (#Ok(#False())) { time.sleep(poll) }
			 & (#Error(failure)) {
				log.warn("jobs cannot be taken", queue = queue.name, error = show(failure))
				time.sleep(poll)
			 }
			serve()
		}
		serve()
	})
	()
}

// Does the jobs that are due, one after the other, and returns how many it has done, such as in a test.
drain = [A, E, N, M](
	queue   : #Queue[A],
	process : (A) <- (..N, #Attempt, #Fail[E]) -> (),
	retry   : schedules.Schedule[(..M)] = usual,
	again   : (E) -> Bool = (_ : E) { #True() },
) <- (_ : #Sql, _ : #Clock, _ : #Log, _ : #Fail[SqlError]) -> Int {
	drain_from(queue, process, retry, again, 0)
}

drain_from = [A, E, N, M](
	queue   : #Queue[A],
	process : (A) <- (..N, #Attempt, #Fail[E]) -> (),
	retry   : schedules.Schedule[(..M)],
	again   : (E) -> Bool,
	done    : Int,
) <- (_ : #Sql, _ : #Clock, _ : #Log, _ : #Fail[SqlError]) -> Int {
	step(queue, process, retry, again, time.#Duration(milliseconds = 60000))
	|> (#Ok(#True())) { drain_from(queue, process, retry, again, done + 1) }
	 & (#Ok(#False())) { done }
	 & (#Error(failure)) { raise(failure) }
}

// Adds a job to the queue at every time of the schedule in the zone, once however many programs do this, until it is
// cancelled. 'value' makes the data of the job from the time at which it is due. Times that pass while no program runs are
// made up for once, with the latest of them.
every = [A](
	queue    : #Queue[A],
	schedule : cron.#Cron,
	value    : (#Instant) -> A,
	zone     : String = "UTC",
) <- (_ : #Sql, clock : #Clock, log : #Log) -> Never {
	pause = catch(() { tick(queue, schedule, value, zone) })
		|> (#Ok(due)) { math.max(0, due.milliseconds - clock.now()) }
		 & (#Error(failure)) {
			log.warn("a job cannot be scheduled", queue = queue.name, error = show(failure))
			1000
		 }
	time.sleep(time.milliseconds(pause))
	every(queue, schedule, value, zone)
}

// The number of jobs that wait or are being done.
waiting = [A](queue : #Queue[A]) -> Int {
	orm.from(jobs.all)
	|> orm.where(orm.all_of(orm.eq(jobs.queue, queue.name), orm.eq(jobs.failed, #False())))
	|> orm.count
}

// The jobs that have failed for good, with their data, if it can be read, and why.
failed = [A](queue : #Queue[A]) -> Array[(id = Int, value = Option[A], error = String)] {
	rows = orm.from(jobs.all)
		|> orm.where(orm.all_of(orm.eq(jobs.queue, queue.name), orm.eq(jobs.failed, #True())))
		|> orm.order_by(orm.asc(jobs.id))
		|> orm.all
	arrays.map(rows, (row) -> (id = Int, value = Option[A], error = String) {
		(id = row.id, value = read(queue, row.data) |> (#Ok(value)) { #Some(value) } & (#Error(_)) { #None() }, error = options.default_value(row.error, ""))
	})
}

// Puts a failed job back into its queue, due now with all its attempts, and says whether there was one.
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

using I.Runtime;

// Whether the task was told to stop, which tells an end that was asked for from a panic.
public static bool Stopped() => Fiber.Current.IsCancelled;

--- i
read = [A](queue : #Queue[A], text : String) {
	catch(() { schema.validate(queue.schema, json.parse(text)) })
	|> (#Ok(#Ok(value))) { #Ok(value) }
	 & (#Ok(#Error(issues))) { #Error(schema.report(issues)) }
	 & (#Error(_)) { #Error("The data is not JSON.") }
}

// Takes a job that is due, if there is one, and does it, and says whether there was one. A task cannot be cancelled
// between the two, so a job that is taken is done or given back.
step = [A, E, N, M](
	queue   : #Queue[A],
	process : (A) <- (..N, #Attempt, #Fail[E]) -> (),
	retry   : schedules.Schedule[(..M)],
	again   : (E) -> Bool,
	lease   : time.#Duration,
) <- (_ : #Sql, _ : #Clock, _ : #Log) -> #Ok[Bool] | #Error[SqlError] {
	scopes.uncancellable(() {
		catch(() { scopes.cancellable(() { claim(queue, lease) }) })
		|> (#Ok(#Some(job))) {
			handle(queue, job, process, retry, again, lease)
			#Ok(#True())
		}
		 & (#Ok(#None())) { #Ok(#False()) }
		 & (#Error(failure)) { #Error(failure) }
	})
}

// Takes the job that has been due for longest, for as long as 'lease' says. Workers that ask at the same time skip the
// jobs of each other.
claim = [A](queue : #Queue[A], lease : time.#Duration) <- (db : #Sql) -> Option[Job] {
	db.transaction(() {
		orm.from(jobs.all)
		|> orm.where(orm.all_of(orm.eq(jobs.queue, queue.name), orm.eq(jobs.failed, #False()), orm.le(jobs.due, time.now())))
		|> orm.order_by(orm.asc(jobs.due))
		|> orm.order_by(orm.asc(jobs.id))
		|> orm.locked(others = "skip")
		|> orm.first
		|> options.map((row) {
			attempts = row.attempts + 1
			change(row.id, row.attempts, orm.set(jobs.attempts, attempts), orm.set(jobs.due, time.add(time.now(), lease)))
			(id = row.id, data = row.data, attempts = attempts)
		})
	})
}

// Does a job while its lease is renewed, and records how it has ended. A worker that stops without recording it, because
// the program panics or ends, leaves the job to the next one when the lease is over, with the attempt counted, so that a
// job that always stops the program fails in the end.
handle = [A, E, N, M](
	queue   : #Queue[A],
	job     : Job,
	process : (A) <- (..N, #Attempt, #Fail[E]) -> (),
	retry   : schedules.Schedule[(..M)],
	again   : (E) -> Bool,
	lease   : time.#Duration,
) <- (_ : #Sql, _ : #Clock, log : #Log) -> () {
	exhausted = job.attempts > 1 && options.is_none(retry(job.attempts - 2))
	states.cell(#False(), (settled : () -> Bool, settle : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) {
		scopes.ensure(
			() {
				(exhausted, read(queue, job.data))
				|> ((#True(), _)) {
					log.error("a job has failed for good", queue = queue.name, id = job.id, error = "The worker stopped.")
					record(job, () { give_up(job.id, job.attempts, "The worker stopped during the last attempt.") })
				}
				 & ((#False(), #Error(issues))) {
					log.error("a job cannot be read", queue = queue.name, id = job.id, error = issues)
					record(job, () { give_up(job.id, job.attempts, issues) })
				 }
				 & ((#False(), #Ok(value))) {
					catch(() {
						scopes.cancellable(() {
							tasks.race_first(arrays.of(
								() { process(value) <- (#Attempt(job = job.id, number = job.attempts)) },
								() { renew(job, lease) },
							))
						})
					})
					|> (#Ok(_)) { record(job, () { finish(job.id, job.attempts) }) }
					 & (#Error(failure)) {
						why = show(failure)
						again(failure)
						|> (#True()) { retry(job.attempts - 1) } & (#False()) { #None() }
						|> (#Some(pause)) {
							log.warn("a job failed", queue = queue.name, id = job.id, attempt = job.attempts, error = why)
							due = time.add(time.now(), pause)
							record(job, () { change(job.id, job.attempts, orm.set(jobs.due, due), orm.set(jobs.error, #Some(why))) })
						}
						 & (#None()) {
							log.error("a job has failed for good", queue = queue.name, id = job.id, error = why)
							record(job, () { give_up(job.id, job.attempts, why) })
						 }
					 }
				 }
				settle(#True())
			},
			// A job that its worker is told to stop doing is due again at once, and the attempt does not count.
			() {
				settled() || not(stopped())
				|> (#True()) { () }
				 & (#False()) {
					record(job, () {
						change(job.id, job.attempts, orm.set(jobs.attempts, job.attempts - 1), orm.set(jobs.due, time.now()))
					})
				 }
			},
		)
	})
}

// Changes what is known of a job. A database that cannot be reached leaves it to the next worker when the lease is over.
record = [N](job : Job, save : () <- (..N, #Fail[SqlError]) -> ()) <- (log : #Log) -> () {
	catch(save)
	|> (#Ok(_)) { () }
	 & (#Error(failure)) { log.warn("a job could not be recorded", id = job.id, error = show(failure)) }
}

// Renews the lease of a job until the task is cancelled, three times in each lease.
renew = (job : Job, lease : time.#Duration) <- (_ : #Sql, _ : #Clock, _ : #Log) -> () {
	time.sleep(time.milliseconds(math.max(lease.milliseconds / 3, 1)))
	record(job, () { change(job.id, job.attempts, orm.set(jobs.due, time.add(time.now(), lease))) })
	renew(job, lease)
}

finish = (id : Int, attempts : Int) {
	_ = orm.from(jobs.all) |> orm.where(mine(id, attempts)) |> orm.delete
	()
}

give_up = (id : Int, attempts : Int, why : String) {
	change(id, attempts, orm.set(jobs.failed, #True()), orm.set(jobs.error, #Some(why)))
}

// Changes a job, unless another worker has taken it since, because this one took longer than its lease.
change = (id : Int, attempts : Int, ..changes : orm.#Change) {
	_ = orm.from(jobs.all) |> orm.where(mine(id, attempts)) |> orm.update(..changes)
	()
}

mine = (id : Int, attempts : Int) { orm.all_of(orm.eq(jobs.id, id), orm.eq(jobs.attempts, attempts)) }

// Adds the job of the latest time of the schedule that has come since the one before, unless another program has, and
// returns the next time.
tick = [A](queue : #Queue[A], schedule : cron.#Cron, value : (#Instant) -> A, zone : String) <- (db : #Sql) -> #Instant {
	times = show(schedule)
	row = orm.all_of(orm.eq(timetable.queue, queue.name), orm.eq(timetable.times, times), orm.eq(timetable.zone, zone))
	db.transaction(() {
		now = time.now()
		orm.from(timetable.all)
		|> orm.where(row)
		|> orm.first
		|> (#None()) {
			// A schedule that is new has its first job at its next time.
			remember(queue.name, times, zone, now.milliseconds)
			cron.next(schedule, now, zone)
		}
		 & (#Some(found)) {
			due = cron.next(schedule, #Instant(milliseconds = found.last), zone)
			due.milliseconds > now.milliseconds
			|> (#True()) { due }
			 & (#False()) {
				latest = latest_time(schedule, due, now, zone)
				// Only one program changes the row from what it was.
				changed = orm.from(timetable.all)
					|> orm.where(orm.all_of(row, orm.eq(timetable.last, found.last)))
					|> orm.update(orm.set(timetable.last, latest.milliseconds))
				@if(changed == 1, {
					_ = add(queue, value(latest))
					()
				}, ())
				cron.next(schedule, latest, zone)
			 }
		 }
	})
}

remember = (queue : String, times : String, zone : String, last : Int) <- (db : #Sql) {
	catch(() { db.transaction(() { orm.insert(timetable.all, (queue = queue, times = times, zone = zone, last = last)) }) })
	|> (#Ok(_)) { () }
	 & (#Error(failure)) {
		// Another program was first.
		failure |> (#Violation(constraint = "unique", ..)) { () } & (other) { raise(other) }
	 }
}

latest_time = (schedule : cron.#Cron, found : #Instant, now : #Instant, zone : String) -> #Instant {
	following = cron.next(schedule, found, zone)
	following.milliseconds <= now.milliseconds
	|> (#True()) { latest_time(schedule, following, now, zone) }
	 & (#False()) { found }
}
