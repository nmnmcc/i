// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Time. '#Clock' is the service that has it. A function that reads the time or waits names it:
//
//     stamped = (text : String) <- (clock : #Clock) -> String { show(clock.now()) <> " " <> text }
//
// 'main' receives 'live', the clock of the computer. A test provides 'virtual', whose time passes only when the program
// waits for it, so the test is fast and always gives the same result.

(
	(csharp) = std/languages,
)

(
	#Clock(..),
	live,
	elapsed,
	virtual,
)

--- csharp pure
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

public static long WallClock([Need] Foreign foreign) => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

public static long Monotonic([Need] Foreign foreign) => global::System.Environment.TickCount64;

public static async Task Pause(long milliseconds, [Need] Foreign foreign)
{
    // 'Task.Delay' takes at most about 49 days at a time.
    const long Longest = 1_000_000_000;
    for (; milliseconds > Longest; milliseconds -= Longest)
        await Task.Delay(TimeSpan.FromMilliseconds(Longest), Fiber.Cancellation);
    if (milliseconds > 0) await Task.Delay(TimeSpan.FromMilliseconds(milliseconds), Fiber.Cancellation);
}

// The time of a bubble. When none of its tasks can go on, it is the time at which the next of those that sleep wakes.
// One task wakes at a time, also of several that sleep until the same moment, so that they always go on in the same
// order: that in which they began to sleep.
private sealed class Time
{
    private readonly Bubble bubble;
    // In the order in which they wake, each with whether it is in the bubble. It is also the lock.
    private readonly PriorityQueue<(TaskCompletionSource End, bool Counts), (long At, long Order)> sleepers = new();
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
        lock (sleepers) sleepers.Enqueue((sleeper, Bubble.Current == bubble), (now + milliseconds, order++));
        using (cancellation.UnsafeRegister(_ => sleeper.TrySetCanceled(cancellation), null))
            await Bubble.Idle(bubble, sleeper.Task);
    }

    private void Advance()
    {
        while (true)
        {
            (TaskCompletionSource End, bool Counts) next;
            lock (sleepers)
            {
                if (!sleepers.TryDequeue(out next, out var wakes)) break;
                if (next.End.Task.IsCompleted) continue;
                Volatile.Write(ref now, wakes.At);
            }
            // The bubble does not notice when a task from outside, such as one that a request to a server has started,
            // waits again, so the time goes on without it.
            if (next.End.TrySetResult() && next.Counts) return;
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
// A #Clock is the clock of the program: it tells the time, and waits.
#Clock = (
	// The time of day, in milliseconds since 1970-01-01 UTC. It can jump when the clock of the computer is set.
	now = () -> Int,
	// Milliseconds since an arbitrary moment. They never go backwards, so they measure durations.
	ticks = () -> Int,
	// Waits for a number of milliseconds. A number that is not positive does not wait.
	sleep = (Int) -> (),
)

// live returns the clock of the computer.
live = () <- (foreign : #Foreign) -> #Clock {
	#Clock(
		now   = () { wall_clock() <- (foreign) },
		ticks = () { monotonic() <- (foreign) },
		sleep = (milliseconds) { pause(milliseconds) <- (foreign) },
	)
}

// elapsed runs 'body' and returns its result and how long it took, in milliseconds.
elapsed = [A, N](body : () <- (..N) -> A) <- (clock : #Clock) -> (value = A, milliseconds = Int) {
	start = clock.ticks()
	value = body()
	(value = value, milliseconds = clock.ticks() - start)
}

// virtual runs 'body' with a clock that starts at 'start', whose time passes only while every task that 'body' starts
// waits: for the clock, or for another of these tasks. It is then the time at which the next one that sleeps wakes, at
// once. So an hour takes no time, and tasks that sleep at the same time wake in the order of their times.
//
// If none sleeps, the tasks wait for each other forever, and the program stops. The time does not pass while a task
// waits for something else, such as the network, or for a queue or a state that was made outside of 'body'.
virtual = [A, N](start : Int, body : () <- (..N, #Clock) -> A) -> A {
	imagine(start, (now, sleep) { body() <- (#Clock(now = now, ticks = now, sleep = sleep)) })
}
