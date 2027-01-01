// SPDX-License-Identifier: GPL-3.0-or-later

// A task that computes or waits in a C callback gives other tasks a turn.

pass : () -> Int = @extern("gate_pass")
open : () -> () = @extern("gate_open")
stopped : () -> Int = @extern("gate_stopped")
stop : () -> () = @extern("gate_stop")

apply : [N]((Int) <- (..N) -> Int, Int) <- (..N) -> Int = @extern("gate_apply", pure = #True())

// Enough tasks that every processor of any computer has some to do.
task_count = 100

// Computes until the state is 1. The loop is a call in tail position.
spin = () <- (flag : #State[Int]) -> Int {
	flag.get() |> (1) { 1 } & (_) { spin() }
}

// The same from the bottom of a recursion that is deep.
recurse = (depth : Int) <- (_ : #State[Int]) -> Int {
	depth |> (0) { spin() } & (_) { recurse(depth - 1) + 0 }
}

// Computes until told to stop, with a call to C on each turn.
watch = () -> Int { stopped() |> (1) { 1 } & (_) { watch() } }

// Sleeps so many times that it ends only if the tasks that compute make room for it each time.
sleep_repeatedly = (count : Int) {
	count |> (0) { () } & (_) {
		time.sleep(time.milliseconds(2))
		sleep_repeatedly(count - 1)
	}
}

// Runs the tasks while another one sets the state that they wait for.
run_released = [N](work : () <- (..N, #State[Int]) -> Int) -> Int {
	(total, _) = states.run(0, () <- (flag : #State[Int]) -> Int {
		(results, _) = tasks.both(
			() { tasks.replicate(task_count, work) },
			() {
				sleep_repeatedly(20)
				flag.put(1)
			},
		)
		arrays.sum(results)
	})
	total
}

main = () {
	print("computing: " <> show(run_released(spin)))
	print("deep: " <> show(run_released(() -> Int { recurse(2000) })))
	print("synchronous: " <> show(run_released(() -> Int { apply((value : Int) -> Int { spin() + value }, 0) })))
	(passed, _) = tasks.both(
		() { tasks.replicate(task_count, () { pass() }) },
		() {
			sleep_repeatedly(20)
			open()
		},
	)
	print("blocking: " <> show(arrays.sum(passed)))
	(watched, _) = tasks.both(
		() { tasks.replicate(task_count, watch) },
		() {
			sleep_repeatedly(20)
			stop()
		},
	)
	print("plain: " <> show(arrays.sum(watched)))
}
