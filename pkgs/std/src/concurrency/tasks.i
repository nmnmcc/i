// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Tasks: functions that run at the same time. A task runs on one of the few threads of the program, and holds none
// while it waits, so there can be as many tasks as memory holds. They can share any value, because values cannot
// change. They share the services of their caller, such as its console and its log.
//
// Concurrency is structured: no task runs longer than the function that started it, or than the scope that it was
// started in. When a task fails, or when its result is no longer wanted, the others are cancelled. A cancelled task
// ends where it waits, such as in 'clock.sleep' or on a queue, and if it computes, where a function next calls itself.
// Who cancels it waits until it has ended and has cleaned up.
//
// A panic of any task stops the program, after every task has cleaned up. Nothing has to wait for the task to hear of
// it.
//
// A call of .NET in a region that ends with an 'OperationCanceledException' that no cancellation of i caused, such as
// at a time limit of its own, ends the task as cancellation does, and nothing reports it if nothing waits for the task.
// A region that makes such calls turns the exception into a failure.
//
//     (user, orders) = tasks.both(() { load_user(id) }, () { load_orders(id) })

(
	std/collections/arrays,
	(#Scope) = std/concurrency/scopes,
	(if, show) = std/core,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	std/system/time/time,
)

(
	#Task(..),
	#Cancelled(..),
	Exit,
	start,
	all,
	replicate,
	map,
	both,
	race,
	race_first,
	contest,
	timeout,
)

--- csharp pure
using System;
using System.Collections.Immutable;
using System.Runtime.ExceptionServices;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

// What the others are cancelled for: the first failure, the first result, or either.
private enum Until { Failure, Result, End }

// Runs the tasks 0 to 'count' - 1, at most 'concurrency' of them at the same time, passes their results to 'keep', and
// returns when all of them have ended. The first failure reaches the caller, unless there is a result that was waited
// for. A task can also decide before its end that the others are not needed, with the function that it receives.
private static async ValueTask Supervise<A>(
    long count, long concurrency, Until until, Func<long, Action, ValueTask<A>> task, Action<long, A> keep)
{
    var fibers = new Fiber[(int)Math.Max(0, Math.Min(Math.Min(count, concurrency), Array.MaxLength))];
    if (fibers.Length == 0) return;
    var ended = new TaskCompletionSource();
    var left = fibers.Length;
    Exception error = null;
    // The task whose end counts, once that is certain. How the others end means nothing, unless one of them panics.
    Fiber chosen = null;
    long next = 0;

    void Stop(Fiber except)
    {
        foreach (var fiber in fibers)
            if (fiber != except) fiber.Cancel();
    }

    bool Choose()
    {
        var current = Fiber.Current;
        var before = Interlocked.CompareExchange(ref chosen, current, null);
        if (before == null) Stop(current);
        return before == null || before == current;
    }

    async Task Work()
    {
        try
        {
            while (Volatile.Read(ref chosen) == null)
            {
                var index = Interlocked.Increment(ref next) - 1;
                if (index >= count) break;
                Fiber.Current.ThrowIfCancelled();
                var result = await task(index, () => Choose());
                if (until == Until.Failure || Choose()) keep(index, result);
            }
        }
        catch (Exception e)
        {
            // Until there is a result, a failure is only kept.
            var counts = until == Until.Result ? Volatile.Read(ref chosen) == null : Choose();
            if (counts || Runtime.IsPanic(e))
                lock (fibers) error = error == null ? e : Runtime.Worse(error, e);
            if (Runtime.IsPanic(e)) Stop(null);
        }
        if (Interlocked.Decrement(ref left) == 0) ended.SetResult();
    }

    for (var i = 0; i < fibers.Length; i++) fibers[i] = new Fiber(Work);
    foreach (var fiber in fibers) fiber.Start();
    // None outlives this call.
    using (Fiber.Cancellation.Register(() => Stop(null))) await Bubble.Idle(Bubble.Current, ended.Task);
    // A failure that came before the result that was waited for is not one.
    if (error != null && (until != Until.Result || chosen == null || Runtime.IsPanic(error)))
        ExceptionDispatchInfo.Throw(error);
}

public static async ValueTask<ImmutableArray<A>> RunAll<A>(long count, long concurrency, Func<long, ValueTask<A>> task)
{
    var results = new A[count];
    await Supervise(count, concurrency, Until.Failure, (index, _) => task(index), (index, result) => results[index] = result);
    return ImmutableCollectionsMarshal.AsImmutableArray(results);
}

public static async ValueTask<(A, B)> RunBoth<A, B>(Func<ValueTask<A>> first, Func<ValueTask<B>> second)
{
    A a = default;
    B b = default;
    await RunAll(2, 2, async index =>
    {
        if (index == 0) a = await first();
        else b = await second();
        return 0;
    });
    return (a, b);
}

// The result of one of the tasks, of which there is at least one: the first that returns one, if 'needsResult', and
// otherwise the first that ends.
public static async ValueTask<A> RunRace<A>(long count, bool needsResult, Func<long, Action, ValueTask<A>> task)
{
    var winner = default(A);
    await Supervise(count, count, needsResult ? Until.Result : Until.End, task, (_, value) => winner = value);
    return winner;
}

// Starts a task that 'adopt' gives to a scope. The functions wait for its result, and cancel it. A failure that nothing
// waits for when it happens is reported, or nobody would ever hear of it; 'failure' says it, and is empty otherwise.
public static (Func<ValueTask<A>>, Func<ValueTask>) Launch<A>(
    Func<ValueTask<A>> body, Func<ValueTask<A>> cancelled, Func<A, ValueTask<string>> failure,
    Func<Action, Func<ValueTask>, Action<bool>> adopt)
{
    A result = default;
    var awaited = false;
    // Decides together with 'awaited' whether anything has heard of a failure.
    var gate = new object();
    var unheard = Unheard.Current;
    Action<bool> ended = null;
    var home = Bubble.Current;
    var fiber = new Fiber(async () =>
    {
        try
        {
            Fiber.Current.ThrowIfCancelled();
            result = await body();
            if (!Volatile.Read(ref awaited) && await failure(result) is { Length: > 0 } found)
                lock (gate)
                {
                    if (!awaited)
                    {
                        // A test fails with it, unless something waits for the task before the test ends.
                        if (unheard != null) unheard.Add(gate, found);
                        // With the line ending of i, which is that of 'print_error' on every system.
                        else Console.Error.Write($"A task failed, and nothing was waiting for it: {found}\n");
                    }
                }
        }
        catch (Exception e)
        {
            ended(e is not OperationCanceledException);
            throw;
        }
        ended(false);
    });

    // Returns when the task has ended. An error that is not the end of a cancelled task goes on to whoever waits.
    async ValueTask End(CancellationToken cancellation)
    {
        var end = fiber.Ended;
        if (!end.IsCompleted)
            await Bubble.Idle(home, end.WaitAsync(cancellation)).ConfigureAwait(
                ConfigureAwaitOptions.ContinueOnCapturedContext | ConfigureAwaitOptions.SuppressThrowing);
        if (!end.IsCompleted) Fiber.Current.ThrowIfCancelled();
        if (fiber.Ended.IsFaulted) await fiber.Ended;
    }

    ended = adopt(fiber.Cancel, () => End(CancellationToken.None));
    fiber.Start();
    return (
        async () =>
        {
            lock (gate)
            {
                Volatile.Write(ref awaited, true);
                unheard?.Remove(gate);
            }
            await End(Fiber.Cancellation);
            return fiber.Ended.IsCanceled ? await cancelled() : result;
        },
        async () =>
        {
            fiber.Cancel();
            await End(Fiber.Cancellation);
        });
}

public static R Leave<R>() => throw new OperationCanceledException("A task was joined that had been cancelled.");

// Cancels 'task' when 'wait' returns. If the task ends at the same time, its result counts, so that nothing is lost.
public static async ValueTask<Option<A>> RunWithin<A>(Func<ValueTask> wait, Func<ValueTask<A>> task)
{
    var home = Bubble.Current;
    A result = default;
    var late = false;
    var fiber = new Fiber(async () =>
    {
        Fiber.Current.ThrowIfCancelled();
        result = await task();
    });
    var limit = new Fiber(async () =>
    {
        Fiber.Current.ThrowIfCancelled();
        await wait();
        late = true;
        fiber.Cancel();
    });

    Task End(Fiber one) => Bubble.Idle(home, one.Ended);

    using (Fiber.Cancellation.Register(fiber.Cancel))
    {
        limit.Start();
        fiber.Start();
        await End(fiber).ConfigureAwait(
            ConfigureAwaitOptions.ContinueOnCapturedContext | ConfigureAwaitOptions.SuppressThrowing);
    }
    limit.Cancel();
    await End(limit).ConfigureAwait(
        ConfigureAwaitOptions.ContinueOnCapturedContext | ConfigureAwaitOptions.SuppressThrowing);
    if (limit.Ended.IsFaulted) await limit.Ended;
    if (late && fiber.Ended.IsCanceled && !Fiber.Cancellation.IsCancellationRequested) return new None();
    await fiber.Ended;
    return new Some<A>(result);
}

--- i

// A #Task is a task that runs beside the code that started it.
#Task = [A, E](
	// Waits until the task has ended, and says how it ended.
	await = () -> Exit[A, E],
	// Waits until the task has ended, and returns its result or raises its failure. A task that joins one that was
	// cancelled ends like it.
	join = () <- (#Fail[E]) -> A,
	// Cancels the task, and returns when it has ended.
	cancel = () -> (),
)

// #Cancelled says that a task was cancelled before it ended.
#Cancelled = ()

// Exit is how a task has ended: with its result, with the failure that it raised, or cancelled.
Exit = [A, E] #Ok[A] | #Error[E] | #Cancelled

// start starts a task that runs until it ends or the scope of the caller does, whichever is first:
//
//     scopes.run(() {
//         _ = tasks.start(send_heartbeats)
//         download()
//     })
//
// A failure is kept for those who wait for the task. If none waits when it happens, it is also written to standard
// error; a task that is to fail without a word catches its failures itself.
start = [A, E, N](body : () <- (..N, #Fail[E]) -> A) <- (scope : #Scope) -> #Task[A, E] {
	(await, cancel) = launch(
		() -> Exit[A, E] { catch(body) },
		() -> Exit[A, E] { #Cancelled() },
		(exit : Exit[A, E]) -> String {
			exit
			|> (#Ok(_)) { "" }
			 & (#Error(error)) { show(error) }
			 & (#Cancelled()) { "" }
		},
		scope.adopt,
	)
	#Task(
		await = await,
		join = () <- (_ : #Fail[E]) -> A {
			await()
			|> (#Ok(value)) { value }
			 & (#Error(error)) { raise(error) }
			 & (#Cancelled()) { leave[Never]() }
		},
		cancel = cancel,
	)
}

// all runs all the tasks at the same time, so that they can wait for each other, and returns their results in the order
// of the tasks. The first failure cancels the others and is raised to the caller. Because it starts every task at once,
// use 'map' for many tasks of one kind.
all = [A, N](tasks : Array[() <- (..N) -> A]) -> Array[A] {
	count = arrays.length(tasks)
	run_all(count, count, (index) -> A { arrays.at(tasks, index)() })
}

// replicate runs 'count' copies of 'task' at the same time, such as the workers of a queue, and returns their results.
// A 'count' below 1 runs none.
replicate = [A, N](count : Int, task : () <- (..N) -> A) -> Array[A] {
	run_all(count, count, (_) -> A { task() })
}

// map applies 'change' to the elements, at most 'concurrency' of them at the same time, and returns the results in the
// order of the elements. The first failure cancels the other tasks and is raised to the caller. A 'concurrency' below 1
// stops the program.
map = [A, B, N](items : Array[A], change : (A) <- (..N) -> B, concurrency : Int = 16) -> Array[B] {
	@if(concurrency > 0, (), panic("tasks.map: 'concurrency' must be greater than 0."))
	run_all(arrays.length(items), concurrency, (index) -> B { change(arrays.at(items, index)) })
}

// both runs two tasks of different types at the same time, and returns their results. The first failure cancels the
// other task and is raised to the caller.
both = [A, B, N, M](first : () <- (..N) -> A, second : () <- (..M) -> B) -> (A, B) {
	run_both(first, second)
}

// race returns the result of the first task that returns one, and cancels the others. If all fail, it raises the first
// failure. Without a task, it stops the program.
race = [A, N](tasks : Array[() <- (..N) -> A]) -> A {
	@if(arrays.is_empty(tasks), panic("tasks.race: there is no task."), ())
	run_race(arrays.length(tasks), needs_result = #True(), (index, _) -> A { arrays.at(tasks, index)() })
}

// race_first returns the result, or raises the failure, of the task that ends first, and cancels the others. Without a
// task, it stops the program.
race_first = [A, N](tasks : Array[() <- (..N) -> A]) -> A {
	@if(arrays.is_empty(tasks), panic("tasks.race_first: there is no task."), ())
	contest(arrays.length(tasks), (index, _) -> A { arrays.at(tasks, index)() })
}

// contest runs 'task' for each number below 'count'. The result is that of the first that ends, or of the first that
// calls the function that it receives, which cancels the others at once. 'queues.select' is made of this. A 'count'
// below 1 stops the program.
contest = [A, N](count : Int, task : (Int, () -> ()) <- (..N) -> A) -> A {
	@if(count > 0, (), panic("tasks.contest: there is no task."))
	run_race(count, needs_result = #False(), task)
}

// timeout returns the result of 'task', or '#None' if it was cancelled because it did not end within 'duration'.
timeout = [A, N](duration : time.#Duration, task : () <- (..N) -> A) <- (clock : #Clock) -> Option[A] {
	run_within(() { clock.sleep(duration.milliseconds) }, task)
}
