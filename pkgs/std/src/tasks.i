// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Tasks: functions that run at the same time. A task runs on one of the few threads of the program, and holds none while
// it waits, so there can be as many tasks as memory holds. They can share any value, because values cannot change. They
// share the services of their caller, such as its console and its log.
//
// Concurrency is structured: no task runs longer than the function that started it. When a task fails, or when its
// result is no longer wanted, the others are cancelled. A cancelled task ends where it waits, such as in 'clock.sleep' or
// on a queue, and if it computes, where a function next calls itself. The function that started it returns once it has
// ended and has cleaned up: what 'ensure' does to release a resource always runs to its end.

(
	std/arrays,
	(#None, #Some, Option) = std/options,
	std/time,
)

(
	all,
	replicate,
	map,
	both,
	race,
	timeout,
)

--- C#
using System;
using System.Runtime.ExceptionServices;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

// Runs the tasks 0 to 'count' - 1, at most 'limit' of them at the same time, passes each result to 'keep', and returns
// when all of them have ended. The first failure cancels the others and reaches the caller. With 'first', the first
// result does the same to the others, and it is the only one that is kept.
private static async ValueTask Supervise<T>(
    long count, long limit, bool first, Func<long, ValueTask<T>> task, Action<long, T> keep)
{
    var fibers = new Fiber[(int)Math.Max(0, Math.Min(Math.Min(count, limit), Array.MaxLength))];
    if (fibers.Length == 0) return;
    var ended = new TaskCompletionSource();
    var left = fibers.Length;
    ExceptionDispatchInfo failure = null;
    var decided = 0;
    long next = 0;

    // The first that fails, or the first result, decides, and the others are cancelled: how they end means nothing.
    bool Decide() => Interlocked.Exchange(ref decided, 1) == 0;

    void Stop()
    {
        foreach (var fiber in fibers) fiber.Cancel();
    }

    async Task Work()
    {
        try
        {
            while (Volatile.Read(ref decided) == 0)
            {
                var index = Interlocked.Increment(ref next) - 1;
                if (index >= count) break;
                Fiber.Current.ThrowIfCancelled();
                var result = await task(index);
                if (first && !Decide()) break;
                keep(index, result);
                if (first) Stop();
            }
        }
        catch (Exception e)
        {
            if (Decide())
            {
                failure = ExceptionDispatchInfo.Capture(e);
                Stop();
            }
        }
        if (Interlocked.Decrement(ref left) == 0) ended.SetResult();
    }

    for (var i = 0; i < fibers.Length; i++) fibers[i] = new Fiber(Work);
    foreach (var fiber in fibers) fiber.Start();
    // None outlives this call.
    using (Fiber.Cancellation.Register(Stop)) await ended.Task;
    failure?.Throw();
}

public static async ValueTask<T[]> Every<T>(long count, long limit, Func<long, ValueTask<T>> task)
{
    var results = new T[count];
    await Supervise(count, limit, false, task, (index, result) => results[index] = result);
    return results;
}

public static async ValueTask<R> Pair<A, B, R>(
    Func<ValueTask<A>> first, Func<ValueTask<B>> second, Func<A, B, ValueTask<R>> done)
{
    A a = default;
    B b = default;
    await Every(2, 2, async index =>
    {
        if (index == 0) a = await first();
        else b = await second();
        return 0;
    });
    return await done(a, b);
}

public static async ValueTask<T> Fastest<T>(long count, Func<long, ValueTask<T>> task)
{
    if (count == 0) throw new ProgramStoppedException("tasks.race: there is no task.");
    var winner = default(T);
    await Supervise(count, count, true, task, (_, result) => winner = result);
    return winner;
}

public static async ValueTask<R> Within<T, R>(
    long milliseconds, Func<ValueTask<T>> task, Func<T, ValueTask<R>> done, Func<ValueTask<R>> expired)
{
    T result = default;
    var fiber = new Fiber(async () =>
    {
        Fiber.Current.ThrowIfCancelled();
        result = await task();
    });
    var late = false;
    using (Fiber.Cancellation.Register(fiber.Cancel))
    await using (new Timer(_ =>
    {
        late = true;
        fiber.Cancel();
    }, null, Math.Clamp(milliseconds, 0, 4_000_000_000), Timeout.Infinite))
    {
        fiber.Start();
        await fiber.Ended.ConfigureAwait(
            ConfigureAwaitOptions.ContinueOnCapturedContext | ConfigureAwaitOptions.SuppressThrowing);
    }
    if (late && fiber.Ended.IsCanceled && !Fiber.Cancellation.IsCancellationRequested) return await expired();
    await fiber.Ended;
    return await done(result);
}

--- i
// Runs all the tasks at the same time, so they can wait for each other. The results are in the order of the tasks. The
// first failure cancels the other tasks and is raised to the caller.
all = [A, N](tasks : Array[() <- (..N) -> A]) -> Array[A] {
	count = arrays.length(tasks)
	every(count, count, (index : Int) -> A { arrays.at(tasks, index)() })
}

// Runs 'count' copies of a task at the same time, such as the workers of a queue. A 'count' below 1 runs none.
replicate = [A, N](count : Int, task : () <- (..N) -> A) -> Array[A] {
	every(count, count, (_ : Int) -> A { task() })
}

// Applies 'change' to the elements, at most 'limit' of them at the same time. The results are in the order of the
// elements.
map = [A, B, N](items : Array[A], change : (A) <- (..N) -> B, limit : Int = 16) -> Array[B] {
	limit > 0
	|> (#True()) { every(arrays.length(items), limit, (index : Int) -> B { change(arrays.at(items, index)) }) }
	 & (#False()) { panic("tasks.map: 'limit' must be greater than 0.") }
}

// Runs two tasks of different types at the same time.
both = [A, B, N, M](first : () <- (..N) -> A, second : () <- (..M) -> B) -> (A, B) {
	pair(first, second, (a : A, b : B) -> (A, B) { (a, b) })
}

// The result, or the failure, of the task that ends first. The others are cancelled. There must be a task.
race = [A, N](tasks : Array[() <- (..N) -> A]) -> A {
	fastest(arrays.length(tasks), (index : Int) -> A { arrays.at(tasks, index)() })
}

// The result of the task, or '#None' if it was cancelled because it did not end in time. The time is that of the
// computer, also under a clock that a test provides.
timeout = [A, N](duration : time.#Duration, task : () <- (..N) -> A) -> Option[A] {
	within(duration.milliseconds, task, (result : A) -> Option[A] { #Some(result) }, () -> Option[A] { #None() })
}
