// SPDX-License-Identifier: GPL-3.0-or-later

// Tasks share a thread for each processor. A task that computes for long, however it does, does not keep others from
// running: each part here ends only because a task that starts last gets its turn among them.
--- csharp
private static readonly System.Threading.ManualResetEventSlim Gate = new();

// Waits for 'Open' without giving its thread back, as a blocking call of .NET does.
public static long Pass()
{
    Gate.Wait();
    return 1;
}

public static void Open() => Gate.Set();

private static long stopped;

// Both return at once, so a function that calls them cannot wait.
public static long Stopped() => System.Threading.Volatile.Read(ref stopped);

public static void Stop() => System.Threading.Volatile.Write(ref stopped, 1);

// Calls 'f' from a signature that cannot wait.
public static long Apply(System.Func<long, long> f, long value) => f(value);

--- i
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

// Computes until told to stop, in a function that cannot wait, so it keeps its thread while others have their turn.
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
