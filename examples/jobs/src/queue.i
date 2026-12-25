// SPDX-License-Identifier: GPL-3.0-or-later

// Jobs that wait in a table until a worker takes them. Workers of any number of programs can share it: each job is with
// one of them at a time, and if that one disappears, the job is there again when its time is over.

(
	#Job(..),
	prepare,
	add,
	take,
	finish,
	postpone,
	give_up,
	unfinished,
	ended,
)

// A job, and how many workers have had it, with this one.
#Job = (id = Int, task = String, tries = Int)

// 'due' is when a worker can take the job. A job that has been taken is due again when its worker must have failed. One
// with an 'outcome' is over.
jobs = @orm.table(
	"job",
	(
		task    = schema.string |> schema.max_length(200),
		tries   = schema.int,
		due     = time.schema,
		outcome = schema.optional(schema.one_of("done", "given up")),
	),
	key = "id",
)

open = orm.from(jobs.all) |> orm.where(orm.eq(jobs.outcome, #None()))

// Creates the table and an index for 'take', unless they are there.
prepare = () { orm.create(jobs.all, orm.index(jobs.due)) }

// Adds a job, and returns its number.
add = (task : String) -> Int {
	orm.insert(jobs.all, (task = task, tries = 0, due = time.now(), outcome = #None()))
}

// The job that has been due for longest, if there is one, for as long as 'lease' says. Workers that ask at the same time
// skip the jobs of each other, so none of them waits.
take = (lease : time.#Duration) <- (db : #Sql) -> Option[#Job] {
	db.transaction(() {
		open
		|> orm.where(orm.le(jobs.due, time.now()))
		|> orm.order_by(orm.asc(jobs.due))
		|> orm.order_by(orm.asc(jobs.id))
		|> orm.locked(others = "skip")
		|> orm.first
		|> options.map((row) {
			free = #Job(id = row.id, task = row.task, tries = row.tries)
			mine = #Job(..free, tries = free.tries + 1)
			change(free, orm.set(jobs.tries, mine.tries), orm.set(jobs.due, time.add(time.now(), lease)))
			mine
		})
	})
}

finish = (job : #Job) { change(job, orm.set(jobs.outcome, #Some("done"))) }

// Lets the job wait again.
postpone = (job : #Job, pause : time.#Duration) { change(job, orm.set(jobs.due, time.add(time.now(), pause))) }

give_up = (job : #Job) { change(job, orm.set(jobs.outcome, #Some("given up"))) }

// Changes the job, unless another worker has had it since, because this one took too long.
change = (job : #Job, ..changes : orm.#Change) {
	mine = orm.all_of(orm.eq(jobs.id, job.id), orm.eq(jobs.tries, job.tries))
	_ = orm.from(jobs.all) |> orm.where(mine) |> orm.update(..changes)
	()
}

// The number of jobs that are not over, whether a worker has them or not.
unfinished = () -> Int { orm.count(open) }

// The tasks that ended in this way, in the order in which they were added.
ended = (outcome : "done" | "given up") -> Array[(task = String, tries = Int)] {
	orm.from(jobs.all)
	|> orm.where(orm.eq(jobs.outcome, #Some(outcome)))
	|> orm.order_by(orm.asc(jobs.id))
	|> orm.select(@orm.fields((task = jobs.task, tries = jobs.tries)))
	|> orm.all
}
