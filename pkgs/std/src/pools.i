// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Things that are costly to make and that one task uses at a time, such as connections. A pool makes one when a task
// needs it and none is free, keeps it for the next task, and never has more of them than its size:
//
//     pools.run(connect, close, (pool) {
//         tasks.map(questions, (question) { pool.use((connection) { ask(connection, question) }) }, limit = 100)
//     }, size = 8)
//
// The tasks that wait for one are served in order. The one that was used last is used first, so that a program with
// little to do keeps few of them busy.

(
	(#Clock) = std/clock,
	(if) = std/core,
	(catch, raise) = std/failures,
	(#Error, #Ok) = std/results,
	std/scopes,
	std/tasks,
	std/time,
)

(
	#Pool,
	#Full(..),
	#Ended(..),
	run,
)

--- C#
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

private sealed class Pool(int size, Func<ValueTask<object>> open, Func<object, ValueTask> close, Func<object, double, ValueTask<bool>> works)
{
    private readonly Permits free = new(size);
    // Each with the time since which nobody has used it.
    private readonly ConcurrentStack<(object Item, long Since)> idle = new();
    private volatile bool ended;

    public async ValueTask<R> Lend<T, R>(
        Func<Func<ValueTask>, ValueTask> patiently, Func<object, ValueTask<T>> opened, Func<T, ValueTask<R>> work, Func<bool, ValueTask<R>> refused)
    {
        if (!free.TryTake() && !await Wait(patiently)) return await refused(false);
        try
        {
            if (ended) return await refused(true);
            while (idle.TryPop(out var found))
            {
                if (await works(found.Item, Stopwatch.GetElapsedTime(found.Since).TotalMilliseconds))
                    return await Use((T)found.Item, work);
                await close(found.Item);
            }
            return await Use(await opened(await open()), work);
        }
        finally
        {
            free.Give();
        }
    }

    private async ValueTask<R> Use<T, R>(T item, Func<T, ValueTask<R>> work)
    {
        try
        {
            return await work(item);
        }
        finally
        {
            idle.Push((item, Stopwatch.GetTimestamp()));
        }
    }

    // Whether there was a permit in time. A task that waits for it holds no thread.
    private async ValueTask<bool> Wait(Func<Func<ValueTask>, ValueTask> patiently)
    {
        var taken = false;
        try
        {
            await patiently(async () =>
            {
                await free.Take(Fiber.Cancellation);
                taken = true;
            });
            // One that came just when the time was over is used.
            return taken;
        }
        catch
        {
            if (taken) free.Give();
            throw;
        }
    }

    // Waits for those that are in use, refuses who comes later, and closes them all.
    public async ValueTask End()
    {
        for (var i = 0; i < size; i++) await free.Take(CancellationToken.None);
        ended = true;
        for (var i = 0; i < size; i++) free.Give();
        while (idle.TryPop(out var found)) await close(found.Item);
    }
}

public static object Make<T, O>(
    long size, Func<ValueTask<O>> open, Func<T, ValueTask> close, Func<T, double, ValueTask<bool>> works) =>
    new Pool(
        (int)Math.Min(size, int.MaxValue),
        async () => await open(),
        item => close((T)item),
        (item, idle) => works((T)item, idle));

public static ValueTask End(object pool) => ((Pool)pool).End();

public static ValueTask<R> Lend<T, O, R>(
    object pool,
    Func<Func<ValueTask>, ValueTask> patiently,
    Func<O, ValueTask<T>> opened,
    Func<T, ValueTask<R>> work,
    Func<bool, ValueTask<R>> refused) =>
    ((Pool)pool).Lend(patiently, found => opened((O)found), work, refused);

--- i
// 'use' calls a function with one that nobody else uses meanwhile.
#Pool = [A, E](use = [B, N]((A) <- (..N) -> B) <- (..N, #Fail[E | #Full | #Ended]) -> B)

// All of them were in use for longer than the pool lets a task wait.
#Full = ()

// The function that was given to 'run' has returned. This happens to a task that it did not start itself.
#Ended = ()

// Calls 'body' with a pool of at most 'size' things that 'open' makes. They are closed when 'body' has ended and nobody
// uses them any more. A task waits for one as long as 'patience' says. Before one is used again, 'works' receives it and
// for how many milliseconds nobody has used it, and one that does not work is replaced.
run = [A, E, B, N, M, K](
	open     : () <- (..N, #Fail[E]) -> A,
	close    : (A) <- (..M, #Fail[Never]) -> (),
	body     : (#Pool[A, E]) <- (..K) -> B,
	size     : Int = 8,
	patience : time.#Duration = time.seconds(5),
	works    : (A, Float) -> Bool = (_ : A, _ : Float) -> Bool { #True() },
) <- (clock : #Clock) -> B {
	@if(size > 0, (), panic("pools.run: 'size' must be greater than 0."))
	pool = make(
		size,
		() -> #Ok[A] | #Error[E] { catch(open) },
		(item : A) { scopes.uncancellable(() { catch(() { close(item) }) |> (#Ok(_)) { () } }) },
		works,
	)
	scopes.ensure(
		() {
			body(#Pool[A, E](use = [C, L](work : (A) <- (..L) -> C) <- (_ : #Fail[E | #Full | #Ended]) -> C {
				lend(
					pool,
					(wait : () -> ()) {
						_ = tasks.timeout(patience, wait) <- (clock)
						()
					},
					(opened : #Ok[A] | #Error[E]) -> A {
						opened |> (#Ok(item)) { item } & (#Error(failure)) { raise(failure) }
					},
					work,
					(is_over : Bool) -> C { @if(is_over, raise(#Ended()), raise(#Full())) },
				)
			}))
		},
		() { end(pool) },
	)
}
