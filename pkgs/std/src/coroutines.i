// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Coroutines [5.4]: a function that can pause, and continue where it paused.

(
	Step,
	#Done(..),
	#Wait(..),
	start,
	collect,
	drive,
)

--- C#
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

// Runs 'body' until it pauses or returns. The body and the one that resumes it never run at the same time, and neither
// holds a thread while the other runs. A continuation that is never resumed is collected with what it holds.
public static ValueTask<R> Run<O, I, A, R>(
    Func<Func<O, Task<I>>, ValueTask<A>> body,
    Func<A, ValueTask<R>> done,
    Func<O, Func<I, ValueTask<R>>, ValueTask<R>> wait)
{
    var coroutine = new Suspendable<O, I, A>();
    var stopped = coroutine.Resumed();
    return coroutine.Next(stopped, coroutine.Start(body), done, wait);
}

// The values that a generator passes to its function, as an array. The generator does not pause, so this is as fast
// as a loop.
public static async ValueTask<O[]> Collect<O, A>(Func<Func<O, ValueTask>, ValueTask<A>> generator)
{
    var values = new List<O>();
    await generator(value =>
    {
        values.Add(value);
        return default;
    });
    return values.ToArray();
}

private abstract class Running
{
    // The coroutine that started or resumed this one, which it is inside of while it runs.
    public object Parent;
}

private sealed class Suspendable<O, I, A> : Running
{
    // Completes when the body pauses.
    private TaskCompletionSource stopped;
    // Completes when the body is resumed, or null while it runs.
    private TaskCompletionSource<I> resumed;
    private O output;

    public async Task<A> Start(Func<Func<O, Task<I>>, ValueTask<A>> body)
    {
        // The setting holds for the body and what it calls, and not for the caller.
        Coroutine.Current = this;
        return await body(Pause);
    }

    // The body is about to run, on behalf of the current coroutine.
    public Task Resumed()
    {
        Parent = Coroutine.Current;
        stopped = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        return stopped.Task;
    }

    private Task<I> Pause(O value)
    {
        var current = Coroutine.Current;
        while (current is Running running && running != this) current = running.Parent;
        if (current != this || resumed != null) throw new ProgramStoppedException("'pause' was called outside its coroutine.");
        output = value;
        resumed = new TaskCompletionSource<I>(TaskCreationOptions.RunContinuationsAsynchronously);
        var input = resumed.Task;
        stopped.SetResult();
        return input;
    }

    // Waits for the body to pause or return.
    public async ValueTask<R> Next<R>(
        Task paused, Task<A> body, Func<A, ValueTask<R>> done, Func<O, Func<I, ValueTask<R>>, ValueTask<R>> wait)
    {
        await Task.WhenAny(paused, body);
        if (!paused.IsCompleted) return await done(await body);
        var used = 0;
        return await wait(output, input =>
        {
            if (Interlocked.Exchange(ref used, 1) != 0)
                throw new ProgramStoppedException("A continuation can be resumed only once.");
            var next = Resumed();
            var source = resumed;
            resumed = null;
            source.SetResult(input);
            return Next(next, body, done, wait);
        });
    }
}

--- i
#Done = [A](A)
#Wait = [O, I, A](O, (I) -> Step[O, I, A])
Step = [O, I, A] #Done[A] | #Wait[O, I, A]

// Runs 'body' until it calls 'pause' or returns.
start = [O, I, A, N](body : ((O) -> I) <- (..N) -> A) -> Step[O, I, A] {
	run(
		body,
		(value : A) -> Step[O, I, A] { #Done(value) },
		(output : O, resume : (I) -> Step[O, I, A]) -> Step[O, I, A] { #Wait(output, resume) },
	)
}

// Answers every pause of a coroutine with 'answer' until it returns.
drive = [O, I, A, N](step : Step[O, I, A], answer : (O) <- (..N) -> I) -> A {
	step
	|> (#Done(value)) { value }
	 & (#Wait(output, resume)) { drive(resume(answer(output)), answer) }
}
