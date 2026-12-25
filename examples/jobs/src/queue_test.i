// SPDX-License-Identifier: GPL-3.0-or-later

// The tests of 'queue' and 'workers'. Each has a database of its own in memory, and a clock that moves by itself.

(
	jobs/queue,
	jobs/workers,
)

(
	the_oldest_job_comes_first,
	a_job_is_with_one_worker,
	a_job_whose_worker_is_gone_comes_back,
	a_worker_that_is_late_changes_nothing,
	a_job_that_fails_is_tried_later,
	a_job_that_always_fails_is_given_up,
	workers_wait_for_the_jobs_of_others,
)

#Broken = ()

// Runs 'body' with a table that has these jobs, one second after another.
with_jobs = [A, N](names : Array[String], body : () <- (..N, #Sql) -> A) -> A {
	sqlite.memory(() {
		queue.prepare()
		arrays.each(names, (name) {
			_ = queue.add(name)
			time.sleep(time.seconds(1))
		})
		body()
	})
}

taken = () { queue.take(time.minutes(1)) |> options.map((job) { job.task }) }

the_oldest_job_comes_first = () {
	with_jobs(arrays.of("a", "b"), () {
		testing.equal(arrays.of(taken(), taken(), taken()), arrays.of(#Some("a"), #Some("b"), #None()))
	})
}

a_job_is_with_one_worker = () {
	names = arrays.init(30, (n) { "job " <> show(n) })
	with_jobs(names, () {
		found = tasks.replicate(40, taken) |> arrays.choose((one) { one })
		testing.equal(arrays.sort(found), arrays.sort(names))
	})
}

a_job_whose_worker_is_gone_comes_back = () {
	with_jobs(arrays.of("a"), () {
		_ = taken()
		time.sleep(time.seconds(59))
		testing.equal(taken(), #None())
		time.sleep(time.seconds(1))
		testing.equal(queue.take(time.minutes(1)), #Some(queue.#Job(id = 1, task = "a", tries = 2)))
	})
}

a_worker_that_is_late_changes_nothing = () {
	with_jobs(arrays.of("a"), () {
		late = queue.take(time.seconds(5))
		time.sleep(time.seconds(5))
		_ = taken()
		options.each(late, queue.finish)
		testing.equal(queue.unfinished(), 1)
	})
}

// Runs two workers, and returns the jobs that they tried, with the seconds after which each try started.
tried = [N](do : (queue.#Job) <- (..N, #Fail[#Broken]) -> ()) -> Array[(String, Int)] {
	start = time.now()
	seen = queues.unbounded[(String, Int)]()
	workers.work(2, (job) {
		seen.offer((job.task, time.elapsed_since(start).milliseconds / 1000))
		do(job)
	})
	seen.close()
	queues.drain(seen)
}

a_job_that_fails_is_tried_later = () {
	log.silent(() {
		with_jobs(arrays.of("a"), () {
			found = tried((job) { @if(job.tries < 3, raise(#Broken()), ()) })
			testing.equal(found, arrays.of(("a", 0), ("a", 1), ("a", 3)))
			testing.equal(queue.ended("done"), arrays.of((task = "a", tries = 3)))
		})
	})
}

a_job_that_always_fails_is_given_up = () {
	log.silent(() {
		with_jobs(arrays.of("a"), () {
			testing.equal(tried((_) { raise(#Broken()) }), arrays.of(("a", 0), ("a", 1), ("a", 3), ("a", 7)))
			testing.equal(queue.ended("given up"), arrays.of((task = "a", tries = 4)))
			testing.equal(queue.unfinished(), 0)
		})
	})
}

// The worker that has nothing to do stays, but it stops soon after the other one has finished.
workers_wait_for_the_jobs_of_others = () {
	with_jobs(arrays.of("a"), () {
		start = time.now()
		testing.equal(tried((_) { time.sleep(time.milliseconds(19500)) }), arrays.of(("a", 0)))
		testing.equal(time.elapsed_since(start), time.seconds(20))
	})
}
