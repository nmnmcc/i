// SPDX-License-Identifier: GPL-3.0-or-later

// Workers that do the jobs of the table until every job is over.

(
	(#Job) = jobs/queue,
)

(
	work,
)

// A worker that has had a job for so long has failed.
lease = time.minutes(1)

// How long a worker that has found no job waits before it looks again.
pause = time.seconds(1)

// A job that has failed so many times is given up.
most = 4

// Runs 'count' workers, which call 'do' for each job. A job whose function fails is done again: after a second, and then
// after twice as long each time.
work = [E, N](count : Int, do : (#Job) <- (..N, #Fail[E]) -> ()) {
	_ = tasks.replicate(count, () { until_all_are_over(do) })
	()
}

until_all_are_over = [E, N](do : (#Job) <- (..N, #Fail[E]) -> ()) <- (log : #Log) -> () {
	queue.take(lease)
	|> (#Some(job)) {
		catch(() { do(job) })
		|> (#Ok(_)) { queue.finish(job) }
		 & (#Error(problem)) {
			log.warn("A job failed.", task = job.task, tries = job.tries, problem = problem)
			@if(job.tries < most, queue.postpone(job, time.seconds(math.power(2, job.tries - 1))), queue.give_up(job))
		 }
		until_all_are_over(do)
	}
	 & (#None()) {
		// Another worker can have a job that comes back, and another program can add one.
		@if(queue.unfinished() == 0, (), {
			time.sleep(pause)
			until_all_are_over(do)
		})
	 }
}
