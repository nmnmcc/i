// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Time. A function that reads the time or waits needs '#Clock'. 'main' receives the real clock; a test provides
// 'virtual', whose time passes only when the program waits for it, so the test is fast and always gives the same result.

(
	#Clock(..),
	now,
	ticks,
	sleep,
	elapsed,
	virtual,
)

--- C#
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

public static async ValueTask<R> Imagine<R>(
    long start, Func<Func<long>, Func<long, ValueTask>, ValueTask<R>> body)
{
    var time = new Time(start, Fiber.Current);
    R result = default;
    try
    {
        await time.Run(async () => result = await body(() => time.Now, time.Sleep));
    }
    catch (OperationCanceledException) when (time.Stopped)
    {
        throw Time.Deadlock();
    }
    return result;
}

// The time of a bubble. When none of its tasks can go on, it is the time at which the next of those that sleep wakes. One
// task wakes at a time, also of several that sleep until the same moment, so that they always go on in the same order:
// that in which they began to sleep.
private sealed class Time
{
    private readonly Bubble bubble;
    // In the order in which they wake. It is also the lock.
    private readonly PriorityQueue<TaskCompletionSource, (long At, long Order)> sleepers = new();
    private readonly Fiber owner;
    private long now;
    private long order;

    public Time(long start, Fiber owner)
    {
        now = start;
        this.owner = owner;
        bubble = new Bubble(Advance);
    }

    public long Now => Volatile.Read(ref now);

    // Whether no task could ever have gone on.
    public bool Stopped { get; private set; }

    public static Exception Deadlock() =>
        new ProgramStoppedException("Every task waits for another one, so none of them can go on.");

    public Task Run(Func<Task> body) => bubble.Run(body);

    public async ValueTask Sleep(long milliseconds)
    {
        if (milliseconds <= 0) return;
        var cancellation = Fiber.Cancellation;
        var sleeper = new TaskCompletionSource();
        lock (sleepers) sleepers.Enqueue(sleeper, (now + milliseconds, order++));
        using (cancellation.UnsafeRegister(_ => sleeper.TrySetCanceled(cancellation), null))
            await Bubble.Idle(bubble, sleeper.Task);
    }

    private void Advance()
    {
        while (true)
        {
            TaskCompletionSource next;
            lock (sleepers)
            {
                if (!sleepers.TryDequeue(out next, out var wakes)) break;
                if (next.Task.IsCompleted) continue;
                Volatile.Write(ref now, wakes.At);
            }
            if (next.TrySetResult()) return;
        }
        if (!Stopped)
        {
            Stopped = true;
            owner.Cancel();
            if (!bubble.IsIdle) return;
        }
        // The tasks wait in a cleanup, which nothing can end. A test then fails, and any other program stops.
        if (owner.Abandon(Deadlock())) return;
        Runtime.Report(Deadlock());
        Environment.Exit(134);
    }
}

--- i
#Clock = (
	now   = () -> Int,
	ticks = () -> Int,
	sleep = (Int) -> (),
)

// The time of day, in milliseconds since 1970-01-01 UTC. It can jump when the clock of the computer is set.
now = () <- (clock : #Clock) -> Int { clock.now() }

// Milliseconds since an arbitrary moment. They never go backwards, so they measure durations.
ticks = () <- (clock : #Clock) -> Int { clock.ticks() }

// Waits for a number of milliseconds. A number that is not positive does not wait.
sleep = (milliseconds : Int) <- (clock : #Clock) -> () { clock.sleep(milliseconds) }

// Runs 'body' and measures the time that it takes.
elapsed = [A, N](body : () <- (..N) -> A) <- (clock : #Clock) -> (value = A, milliseconds = Int) {
	start = clock.ticks()
	value = body()
	(value = value, milliseconds = clock.ticks() - start)
}

// Runs 'body' with a clock that starts at 'start', whose time passes only while every task that 'body' starts waits: for
// the clock, or for another of these tasks. It is then the time at which the next one that sleeps wakes, at once. So an
// hour takes no time, and tasks that sleep at the same time wake in the order of their times.
//
// If none sleeps, the tasks wait for each other forever, and the program stops. The time does not pass while a task waits
// for something else, such as the network, or for a queue or a state that was made outside of 'body'.
virtual = [A, N](start : Int, body : () <- (..N, #Clock) -> A) -> A {
	imagine(start, (now : () -> Int, sleep : (Int) -> ()) -> A {
		body() <- (#Clock(now = now, ticks = now, sleep = sleep))
	})
}
