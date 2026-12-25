// SPDX-License-Identifier: GPL-3.0-or-later

// Adds some jobs and does them, with a database in memory and a clock that moves by itself. With the URL of a database,
// such as 'postgresql://user@localhost/shop', it uses that one and the real clock. Several of these programs can then run
// at the same time, and share the jobs.

(
	jobs/queue,
	jobs/workers,
	mysql/mysql,
	postgresql/postgresql,
)

(
	main,
)

#OutOfPaper = ()
#NoSuchAddress = (address = String)

// Prints each job. A job with a longer text takes longer, and some fail, as in real life.
do = (job : queue.#Job) {
	time.sleep(time.milliseconds(10 * strings.length(job.task)))
	(job.task, job.tries)
	|> (("print the report", _ : 1 | 2)) { raise(#OutOfPaper()) }
	 & (("write to nobody", _)) { raise(#NoSuchAddress(address = "nobody")) }
	 & (_) { print("try " <> show(job.tries) <> ": " <> job.task) }
}

run = () {
	queue.prepare()
	arrays.each(arrays.of("print the report", "write to Ada", "write to nobody", "tidy up"), (task) {
		_ = queue.add(task)
		()
	})
	log.silent(() { workers.work(3, do) })
	summary("done", queue.ended("done"))
	summary("given up", queue.ended("given up"))
}

summary = (outcome : String, tasks : Array[(task = String, tries = Int)]) {
	each = arrays.map(tasks, (one) { one.task <> " (" <> show(one.tries) <> ")" })
	print(outcome <> ": " <> strings.join(each, ", "))
}

// The URL is of no database that this program knows.
#UnknownDatabase = (url = String)

main = () <- (process : #Process) {
	url = arrays.get(process.arguments(), 0) |> options.default_value("")
	arrays.at(strings.split(url, ":"), 0)
	|> ("") { clock.virtual(0, () { sqlite.memory(run) }) }
	 & ("postgresql") { postgresql.open(url, run) }
	 & (_ : "mysql" | "mariadb") { mysql.open(url, run) }
	 & (_) { raise(#UnknownDatabase(url = url)) }
}
