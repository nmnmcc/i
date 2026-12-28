// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// How long things live: a resource that is released when it is no longer needed, whatever happens, and a task that does
// not outlive the function that needs it.
//
// 'ensure' cleans up after one function. A scope cleans up after everything that was acquired and started in it, the
// last first, so a function can open a resource and return it. That it leaves something to a scope is a part of its
// type:
//
//     open_log = () <- (_ : #Scope, _ : #Files) -> Log { scopes.acquire(() { open("log") }, close) }
//
// A cleanup runs when its function returns, raises, is cancelled, or panics, and nothing cuts it short.

(
	(catch) = std/failures,
	(csharp) = std/languages,
	(#Ok) = std/results,
)

(
	#Scope(..),
	run,
	defer,
	acquire,
	ensure,
	uncancellable,
	cancellable,
)

--- csharp pure
using System;
using System.Collections.Generic;
using System.Runtime.ExceptionServices;
using System.Threading.Tasks;
using I.Runtime;

public static async ValueTask<R> Protect<R>(Func<ValueTask<R>> body, Func<ValueTask> cleanup)
{
    R result;
    try
    {
        result = await body();
    }
    catch (Exception e)
    {
        try
        {
            await Clean(cleanup);
        }
        catch (Exception other)
        {
            if (Runtime.Worse(e, other) == other) throw;
        }
        throw;
    }
    await Clean(cleanup);
    // Whoever cancelled the task meanwhile does not want the result any more.
    Fiber.Current.ThrowIfCancelled();
    return result;
}

public static async ValueTask<R> Shield<R>(Func<ValueTask<R>> body)
{
    var result = await With(true, Fiber.Current.Shielded, body);
    Fiber.Current.ThrowIfCancelled();
    return result;
}

public static async ValueTask<R> Unshield<R>(Func<ValueTask<R>> body)
{
    var task = Fiber.Current;
    return await With(task.WasShielded, task.WasShielded, () =>
    {
        task.ThrowIfCancelled();
        return body();
    });
}

private static ValueTask<int> Clean(Func<ValueTask> cleanup) => With(true, true, async () =>
{
    await cleanup();
    return 0;
});

private static async ValueTask<R> With<R>(bool shielded, bool before, Func<ValueTask<R>> body)
{
    var task = Fiber.Current;
    var outside = (task.Shielded, task.WasShielded);
    (task.Shielded, task.WasShielded) = (shielded, before);
    try
    {
        return await body();
    }
    finally
    {
        (task.Shielded, task.WasShielded) = outside;
    }
}

// Passes 'cleanup' on together with the services of the caller.
public static void PassOn(Action<Func<ValueTask>> defer, Func<ValueTask> cleanup) => defer(cleanup);

// Calls 'body' with the operations of a new scope, and ends the scope.
public static async ValueTask<R> OpenScope<R>(
    Func<Action<Func<ValueTask>>, Func<Action, Func<ValueTask>, Action<bool>>, ValueTask<R>> body)
{
    var scope = new Scope(Fiber.Current);
    R result = default;
    Exception error = null;
    try
    {
        result = await body(scope.Defer, scope.Adopt);
    }
    catch (Exception e)
    {
        error = e;
    }
    foreach (var finish in scope.Close())
    {
        try
        {
            await Clean(finish);
        }
        catch (Exception e)
        {
            error = error == null ? e : Runtime.Worse(error, e);
        }
    }
    if (error != null) ExceptionDispatchInfo.Throw(error);
    Fiber.Current.ThrowIfCancelled();
    return result;
}

// What a scope has to do when it ends: to clean up, or to cancel a task and wait for it.
private sealed class Step(Action cancel, Func<ValueTask> finish)
{
    public readonly Action Cancel = cancel;
    public readonly Func<ValueTask> Finish = finish;
    public volatile bool Done;
}

private sealed class Scope(Fiber owner)
{
    // In the order in which they were added. It is also the lock.
    private readonly List<Step> steps = new();
    // How many steps there can be before those of the tasks that have ended are removed.
    private int limit = 16;
    private bool closed;

    public void Defer(Func<ValueTask> cleanup)
    {
        if (!Add(new Step(null, cleanup))) throw new ProgramStoppedException("scopes.defer: the scope has ended.");
    }

    // Takes a task that is about to start. The result is to be called when the task has ended, with whether it ended by
    // an error that nobody else hears of. That error ends the scope at once.
    public Action<bool> Adopt(Action cancel, Func<ValueTask> finish)
    {
        var step = new Step(cancel, finish);
        if (!Add(step)) cancel();
        // The tasks of a scope can end at the same time, so none of them takes the lock.
        return broken =>
        {
            if (broken) owner.Cancel();
            else step.Done = true;
        };
    }

    private bool Add(Step step)
    {
        lock (steps)
        {
            if (closed) return false;
            if (steps.Count == limit)
            {
                steps.RemoveAll(step => step.Done);
                limit = Math.Max(16, 2 * steps.Count);
            }
            steps.Add(step);
            return true;
        }
    }

    // What to wait for to end the scope. Tasks that follow one another are cancelled together, so that ending them
    // takes as long as the slowest and not as long as all.
    public IEnumerable<Func<ValueTask>> Close()
    {
        lock (steps) closed = true;
        var cancelled = steps.Count;
        for (var i = steps.Count - 1; i >= 0; i--)
        {
            for (cancelled = Math.Min(cancelled, i + 1); cancelled > 0 && steps[cancelled - 1].Cancel != null; cancelled--)
                steps[cancelled - 1].Cancel();
            if (!steps[i].Done) yield return steps[i].Finish;
        }
    }
}

--- i

// A #Scope holds what outlives the function that made it, until the function that was given to 'run' ends. A function
// that needs '#Scope' leaves something there.
#Scope = (
	// Adds a cleanup that runs when the scope ends. 'defer' of this module is the usual way to use it.
	defer = (() -> ()) -> (),
	// Takes a task that is about to start, with how to cancel it and how to wait for its end. The result is called when
	// the task has ended, with whether it ended by a failure that nothing else hears of, which ends the scope.
	adopt = (cancel : () -> (), wait : () -> ()) -> (Bool) -> (),
)

// run runs 'body' with a scope of its own. When 'body' has ended, however it does, what was deferred runs and the tasks
// that still run are cancelled, the last first. The result is that of 'body'.
run = [A, N](body : () <- (..N, #Scope) -> A) -> A {
	open_scope((defer, adopt) -> A {
		body() <- (#Scope(defer = defer, adopt = (cancel, wait) { adopt(cancel, wait) }))
	})
}

// defer runs 'cleanup' when the scope ends. 'cleanup' answers its own failures, because nobody waits for them any more.
// If the scope has ended already, it stops the program.
defer = [N](cleanup : () <- (..N, #Fail[Never]) -> ()) <- (scope : #Scope) -> () {
	pass_on(scope.defer, () { catch(cleanup) |> (#Ok(_)) { () } })
}

// acquire returns the resource that 'open' makes, and calls 'close' with it when the scope ends. Cancellation cannot
// come between the two.
acquire = [A, N, M](open : () <- (..N) -> A, close : (A) <- (..M, #Fail[Never]) -> ()) <- (_ : #Scope) -> A {
	uncancellable(() {
		resource = open()
		defer(() { close(resource) })
		resource
	})
}

// ensure runs 'cleanup' after 'body', whether 'body' returns, raises, is cancelled, or panics. The result is that of
// 'body'. It is how a resource is released that one function uses:
//
//     connection = open()
//     scopes.ensure(() { use(connection) }, () { close(connection) })
//
// If both raise, the caller receives what 'body' raised. 'cleanup' does not run when 'body' is a coroutine that is
// never resumed.
ensure = [A, N, M](body : () <- (..N) -> A, cleanup : () <- (..M) -> ()) -> A { protect(body, cleanup) }

// uncancellable runs 'body' to its end also when its task is cancelled, which takes effect afterwards. It is for steps
// that belong together, such as to take a job and to do it.
uncancellable = [A, N](body : () <- (..N) -> A) -> A { shield(body) }

// cancellable runs, inside 'uncancellable', a part that can be cancelled after all, such as the wait for the next job:
//
//     scopes.uncancellable(() { work(scopes.cancellable(inbox.take)) })
//
// In a function that is itself called where nothing can be cancelled, such as in a cleanup, this stays so.
cancellable = [A, N](body : () <- (..N) -> A) -> A { unshield(body) }
