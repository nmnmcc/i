// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Things that are costly to make and that one task uses at a time, such as connections. A pool makes one when a task
// needs it and none is free, keeps it for the next task, and never has more of them than its size:
//
//     pools.run(connect, close, (pool) {
//         tasks.map(questions, (question) { pool.use((connection) { ask(connection, question) }) }, concurrency = 100)
//     }, size = 8)
//
// The tasks that wait for one are served in order. The one that was used last is used first, so that a program with
// little to do keeps few of them busy.

(
	std/concurrency/scopes,
	(if) = std/core,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#Ok, Result) = std/results,
	(#Clock) = std/system/clock,
	std/system/time,
)

(
	#Pool(..),
	#Full(..),
	run,
)

--- csharp pure
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Runtime.ExceptionServices;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

// A clock in milliseconds, which only goes forward.
private readonly record struct Clock(Func<ValueTask<long>> Now, Func<long, ValueTask> Sleep);

private sealed class Pool(
    int size, long patience, Clock clock,
    Func<ValueTask<object>> open, Func<object, ValueTask> close, Func<object, long, ValueTask<bool>> works)
{
    private readonly Permits free = new(size);
    // The tasks that wait for a permit, in the order in which they came: when that takes too long, and what ends it.
    private readonly LinkedList<(long Due, CancellationTokenSource Wait)> waiting = new();
    // The task that ends the waits, or null while there are none, and why it could not.
    private Fiber watcher;
    private Exception broken;
    // Each with the time since which nobody has used it.
    private readonly ConcurrentStack<(object Item, long Since)> idle = new();
    private volatile bool ended;

    public async ValueTask<R> Lend<A, R>(
        Func<object, ValueTask<A>> opened, Func<A, ValueTask<R>> work, Func<bool, ValueTask<R>> refused)
    {
        if (!free.TryTake() && !await Wait()) return await refused(false);
        try
        {
            if (ended) return await refused(true);
            while (idle.TryPop(out var found))
            {
                if (await works(found.Item, await clock.Now() - found.Since))
                    return await Use((A)found.Item, work);
                await close(found.Item);
            }
            return await Use(await opened(await open()), work);
        }
        finally
        {
            free.Give();
        }
    }

    private async ValueTask<R> Use<A, R>(A item, Func<A, ValueTask<R>> work)
    {
        try
        {
            return await work(item);
        }
        finally
        {
            idle.Push((item, await clock.Now()));
        }
    }

    // Whether there was a permit in time. A task that waits for it holds no thread, and one task watches the time for
    // all of them: a timer for each would cost more than most waits take.
    private async ValueTask<bool> Wait()
    {
        var now = await clock.Now();
        var due = patience < long.MaxValue - now ? now + patience : long.MaxValue;
        using var wait = CancellationTokenSource.CreateLinkedTokenSource(Fiber.Cancellation);
        var place = new LinkedListNode<(long, CancellationTokenSource)>((due, wait));
        lock (waiting)
        {
            waiting.AddLast(place);
            if (watcher == null && !ended) (watcher = new Fiber(Watch)).Start();
        }
        try
        {
            await free.Take(wait.Token);
            return true;
        }
        catch (OperationCanceledException) when (!Fiber.Cancellation.IsCancellationRequested)
        {
            if (broken != null) ExceptionDispatchInfo.Throw(broken);
            return false;
        }
        finally
        {
            lock (waiting) waiting.Remove(place);
        }
    }

    private async Task Watch()
    {
        try
        {
            while (true)
            {
                var now = await clock.Now();
                long due;
                lock (waiting)
                {
                    foreach (var one in waiting)
                        if (one.Due <= now) one.Wait.Cancel();
                        else break;
                    var next = waiting.First;
                    while (next != null && next.Value.Due <= now) next = next.Next;
                    if (next == null)
                    {
                        watcher = null;
                        return;
                    }
                    due = next.Value.Due;
                }
                await clock.Sleep(due - now);
            }
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            lock (waiting)
            {
                (broken, watcher) = (e, null);
                foreach (var one in waiting) one.Wait.Cancel();
            }
        }
    }

    // Waits for those that are in use, refuses who comes later, and closes them all.
    public async ValueTask End()
    {
        for (var i = 0; i < size; i++) await free.Take(CancellationToken.None);
        Fiber last;
        lock (waiting) (ended, last) = (true, watcher);
        last?.Cancel();
        for (var i = 0; i < size; i++) free.Give();
        while (idle.TryPop(out var found)) await close(found.Item);
        if (last != null)
            await Bubble.Idle(Bubble.Current, last.Ended).ConfigureAwait(
                ConfigureAwaitOptions.ContinueOnCapturedContext | ConfigureAwaitOptions.SuppressThrowing);
    }
}

public static object PoolOf<A, O>(
    long size, long patience, Func<ValueTask<long>> now, Func<long, ValueTask> sleep,
    Func<ValueTask<O>> open, Func<A, ValueTask> close, Func<A, long, ValueTask<bool>> works) =>
    new Pool(
        (int)Math.Min(size, int.MaxValue),
        patience,
        new Clock(now, sleep),
        async () => await open(),
        item => close((A)item),
        (item, idle) => works((A)item, idle));

public static ValueTask End(object pool) => ((Pool)pool).End();

public static ValueTask<R> Lend<A, O, R>(
    object pool, Func<O, ValueTask<A>> opened, Func<A, ValueTask<R>> work, Func<bool, ValueTask<R>> refused) =>
    ((Pool)pool).Lend(found => opened((O)found), work, refused);

--- i

// A #Pool lends the things that it makes to one task at a time each. 'run' provides one.
#Pool = [A, E](
	// Calls a function with one that nobody else uses meanwhile, and returns what the function returns. It raises what
	// the function raises, what making one raises, and '#Full' when all are in use for longer than the pool lets a task
	// wait. Once 'run' has returned, it panics: that is a mistake of a task which the function that was given to 'run'
	// did not start itself.
	use = [B, N]((A) <- (..N) -> B) <- (..N, #Fail[E | #Full]) -> B,
)

// #Full says that all were in use for longer than the pool lets a task wait.
#Full = ()

// run calls 'body' with a pool of at most 'size' things that 'open' makes, and returns what 'body' returns. It closes
// them with 'close', which answers its own failures, when 'body' has ended and nobody uses them any more. A task waits
// for one as long as 'patience' says. Before one is used again, 'works' receives it and for how many milliseconds
// nobody has used it, and one that does not work is replaced. A 'size' below 1 stops the program.
run = [A, E, B, N, M, L](
	open     : () <- (..N, #Fail[E]) -> A,
	close    : (A) <- (..M, #Fail[Never]) -> (),
	body     : (#Pool[A, E]) <- (..L) -> B,
	size     : Int = 8,
	patience : time.#Duration = time.seconds(5),
	works    : (A, Int) <- (..N) -> Bool = (_ : A, _ : Int) -> Bool { #True() },
) <- (clock : #Clock) -> B {
	@if(size > 0, (), panic("pools.run: 'size' must be greater than 0."))
	pool = pool_of(
		size,
		patience.milliseconds,
		clock.ticks,
		clock.sleep,
		() -> Result[A, E] { catch(open) },
		(item : A) { scopes.uncancellable(() { catch(() { close(item) }) |> (#Ok(_)) { () } }) },
		works,
	)
	scopes.ensure(
		() {
			body(#Pool[A, E](use = [R, P](work : (A) <- (..P) -> R) <- (_ : #Fail[E | #Full]) -> R {
				lend(
					pool,
					results.or_raise,
					work,
					(is_over : Bool) -> R {
						@if(
							is_over,
							panic("pools.use: the function that was given to 'run' has returned, so the pool is closed."),
							raise(#Full()),
						)
					},
				)
			}))
		},
		() { end(pool) },
	)
}
