// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Tasks: functions that run at the same time, each on a thread of its own. They can share any value, because values
// cannot change. They share the services of their caller, such as its console and its log.
//
// Concurrency is structured: no task runs longer than the function that started it. When a task fails, or when its
// result is no longer wanted, it is cancelled. A cancelled task stops at its next wait: 'clock.sleep', a queue, or
// another task. A task that never waits runs to its end, and the function that started it waits for it.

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
using System.Collections.Generic;
using System.Runtime.ExceptionServices;
using System.Threading;
using I.Runtime;

// The threads of all tasks of the program. .NET ends a program that asks the system for more threads than it gives,
// which is some twelve thousand on macOS, so tasks stop well before that.
private static long running;
private const long Most = 8000;

// Runs the tasks 0 to 'count' - 1 on 'threads' threads, passes each result to 'keep', and returns when all of them
// have ended. The first failure cancels the others and reaches the caller. With 'first', the first result does the same
// to the others, and it is the only one that is kept.
private static void Supervise<T>(long count, long threads, bool first, Func<long, T> task, Action<long, T> keep)
{
    var outer = Cancellation.Current;
    using var source = CancellationTokenSource.CreateLinkedTokenSource(outer);
    ExceptionDispatchInfo failure = null;
    var decided = 0;
    long next = 0;

    bool Decide() => Interlocked.CompareExchange(ref decided, 1, 0) == 0;

    void Work()
    {
        Cancellation.Current = source.Token;
        while (true)
        {
            var index = Interlocked.Increment(ref next) - 1;
            if (index >= count || source.IsCancellationRequested) return;
            try
            {
                var result = task(index);
                if (!first) keep(index, result);
                else if (Decide())
                {
                    keep(index, result);
                    source.Cancel();
                }
            }
            catch (Exception e)
            {
                // A task that is cancelled fails too, and that failure means nothing.
                if (!source.IsCancellationRequested && Decide())
                {
                    failure = ExceptionDispatchInfo.Capture(e);
                    source.Cancel();
                }
            }
        }
    }

    var number = Math.Max(0, Math.Min(count, threads));
    if (Interlocked.Add(ref running, number) > Most)
    {
        Interlocked.Add(ref running, -number);
        throw new ProgramStoppedException(
            $"tasks: {number} more tasks cannot run at once, as a program runs at most {Most}; 'tasks.map' takes a list of any length.");
    }
    var workers = new List<Thread>();
    try
    {
        for (var i = 0L; i < number; i++)
        {
            var worker = new Thread(Work, 64 * 1024 * 1024) { IsBackground = true };
            worker.Start();
            workers.Add(worker);
        }
    }
    catch (OutOfMemoryException)
    {
        // A system can give fewer. Those that did start are told to stop.
        source.Cancel();
        throw new ProgramStoppedException($"tasks: the system cannot run {number} tasks at once.");
    }
    finally
    {
        // None outlives this call.
        foreach (var worker in workers) worker.Join();
        Interlocked.Add(ref running, -number);
    }
    failure?.Throw();
    outer.ThrowIfCancellationRequested();
}

public static T[] Every<T>(long count, long threads, Func<long, T> task)
{
    var results = new T[count];
    Supervise(count, threads, false, task, (index, result) => results[index] = result);
    return results;
}

public static R Pair<A, B, R>(Func<A> first, Func<B> second, Func<A, B, R> done)
{
    A a = default;
    B b = default;
    Every(2, 2, index =>
    {
        if (index == 0) a = first();
        else b = second();
        return 0;
    });
    return done(a, b);
}

public static T Fastest<T>(long count, Func<long, T> task)
{
    if (count == 0) throw new ProgramStoppedException("tasks.race: there is no task.");
    var winner = default(T);
    Supervise(count, count, true, task, (_, result) => winner = result);
    return winner;
}

public static R Within<T, R>(long milliseconds, Func<T> task, Func<T, R> done, Func<R> expired)
{
    var outer = Cancellation.Current;
    using var source = CancellationTokenSource.CreateLinkedTokenSource(outer);
    source.CancelAfter(TimeSpan.FromMilliseconds(Math.Max(milliseconds, 0)));
    Cancellation.Current = source.Token;
    try
    {
        return done(task());
    }
    catch (OperationCanceledException) when (source.IsCancellationRequested && !outer.IsCancellationRequested)
    {
        return expired();
    }
    finally
    {
        Cancellation.Current = outer;
    }
}

--- i
// Runs all the tasks at the same time, so they can wait for each other. The results are in the order of the tasks. The
// first failure cancels the other tasks and is raised to the caller. A program runs at most 8000 tasks at once; 'map'
// takes a list of any length.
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
