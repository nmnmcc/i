// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Tasks: functions that run at the same time. A task runs on one of the few threads of the program, and holds none while
// it waits, so there can be as many tasks as memory holds. They can share any value, because values cannot change. They
// share the services of their caller, such as its console and its log.
//
// Concurrency is structured: no task runs longer than the function that started it, or than the scope that it was
// started in. When a task fails, or when its result is no longer wanted, the others are cancelled. A cancelled task ends
// where it waits, such as in 'clock.sleep' or on a queue, and if it computes, where a function next calls itself. Who
// cancels it waits until it has ended and has cleaned up.
//
// A panic of any task stops the program, after every task has cleaned up. Nothing has to wait for the task to hear of it.

(
	std/arrays,
	(#Clock) = std/clock,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Scope) = std/scopes,
	std/time,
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

--- C# pure
using System;
using System.Collections.Immutable;
using System.Runtime.ExceptionServices;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

// What the others are cancelled for: the first failure, the first result, or either.
private enum Until { Failure, Result, End }

// Runs the tasks 0 to 'count' - 1, at most 'limit' of them at the same time, passes their results to 'keep', and returns
// when all of them have ended. The first failure reaches the caller, unless there is a result that was waited for. A task
// can also decide before its end that the others are not needed, with the function that it receives.
private static async ValueTask Supervise<T>(
    long count, long limit, Until until, Func<long, Action, ValueTask<T>> task, Action<long, T> keep)
{
    var fibers = new Fiber[(int)Math.Max(0, Math.Min(Math.Min(count, limit), Array.MaxLength))];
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

public static async ValueTask<ImmutableArray<T>> Every<T>(long count, long limit, Func<long, ValueTask<T>> task)
{
    var results = new T[count];
    await Supervise(count, limit, Until.Failure, (index, _) => task(index), (index, result) => results[index] = result);
    return ImmutableCollectionsMarshal.AsImmutableArray(results);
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

public static async ValueTask<T> Fastest<T>(long count, bool result, Func<long, Action, ValueTask<T>> task)
{
    if (count == 0) throw new ProgramStoppedException("tasks: there is no task in the race.");
    var winner = default(T);
    await Supervise(count, count, result ? Until.Result : Until.End, task, (_, value) => winner = value);
    return winner;
}

// Starts a task that 'adopt' gives to a scope, and calls 'use' with functions that wait for its result and that cancel
// it.
public static async ValueTask<R> Launch<T, R>(
    Func<ValueTask<T>> body,
    Func<ValueTask<T>> cancelled,
    Func<Action, Func<ValueTask>, Action<bool>> adopt,
    Func<Func<ValueTask<T>>, Func<ValueTask>, ValueTask<R>> use)
{
    T result = default;
    Action<bool> ended = null;
    var home = Bubble.Current;
    var fiber = new Fiber(async () =>
    {
        try
        {
            Fiber.Current.ThrowIfCancelled();
            result = await body();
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
    return await use(
        async () =>
        {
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
public static async ValueTask<R> Within<T, R>(
    Func<ValueTask> wait, Func<ValueTask<T>> task, Func<T, ValueTask<R>> done, Func<ValueTask<R>> expired)
{
    var home = Bubble.Current;
    T result = default;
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
    if (late && fiber.Ended.IsCanceled && !Fiber.Cancellation.IsCancellationRequested) return await expired();
    await fiber.Ended;
    return await done(result);
}

--- i
// A task that runs beside the code that started it.
//
// 'await' waits until it has ended and says how. 'join' waits and returns the result, or raises the failure; if the task
// was cancelled, the one that joins it ends like it. 'cancel' cancels the task and returns when it has ended.
#Task = [A, E](
	await  = () -> Exit[A, E],
	join   = () <- (#Fail[E]) -> A,
	cancel = () -> (),
)

// How a task that was cancelled before its end has ended.
#Cancelled = ()

// How a task has ended.
Exit = [A, E] #Ok[A] | #Error[E] | #Cancelled

// Starts a task that runs until it ends or its scope does, whichever is first:
//
//     scopes.run(() {
//         _ = tasks.start(send_heartbeats)
//         download()
//     })
//
// A failure is kept for those who wait for the task.
start = [A, E, N](body : () <- (..N, #Fail[E]) -> A) <- (scope : #Scope) -> #Task[A, E] {
	launch(
		() -> Exit[A, E] { catch(body) },
		() -> Exit[A, E] { #Cancelled() },
		scope.adopt,
		(await : () -> Exit[A, E], cancel : () -> ()) -> #Task[A, E] {
			#Task(
				await = await,
				join = () <- (_ : #Fail[E]) -> A {
					await() |> (#Ok(value)) { value } & (#Error(error)) { raise(error) } & (#Cancelled()) { leave[Never]() }
				},
				cancel = cancel,
			)
		},
	)
}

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

// The result of the first task that returns one. The others are cancelled. If all fail, it raises the first failure.
// There must be a task.
race = [A, N](tasks : Array[() <- (..N) -> A]) -> A {
	fastest(arrays.length(tasks), #True(), (index : Int, _ : () -> ()) -> A { arrays.at(tasks, index)() })
}

// The result, or the failure, of the task that ends first. The others are cancelled. There must be a task.
race_first = [A, N](tasks : Array[() <- (..N) -> A]) -> A {
	contest(arrays.length(tasks), (index : Int, _ : () -> ()) -> A { arrays.at(tasks, index)() })
}

// Runs a task for each number below 'count'. The result is that of the first that ends, or of the first that calls the
// function that it receives, which cancels the others at once. 'queues.select' is made of this.
contest = [A, N](count : Int, task : (Int, () -> ()) <- (..N) -> A) -> A { fastest(count, #False(), task) }

// The result of the task, or '#None' if it was cancelled because it did not end in time.
timeout = [A, N](duration : time.#Duration, task : () <- (..N) -> A) <- (clock : #Clock) -> Option[A] {
	within(
		() { clock.sleep(duration.milliseconds) },
		task,
		(result : A) -> Option[A] { #Some(result) },
		() -> Option[A] { #None() },
	)
}
