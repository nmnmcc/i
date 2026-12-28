// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Coroutines [5.4]: a function that can pause, and continue where it paused. It receives a function, 'pause', which
// hands a value to whoever runs the coroutine and returns what the coroutine is continued with:
//
//     two = coroutines.start((pause : (String) -> Int) { pause("first") + pause("second") })
//     coroutines.drive(two, strings.length) // 11
//
// A continuation is resumed only once, and 'pause' is called only inside its coroutine.

(
	(csharp) = std/languages,
)

(
	Step,
	#Done(..),
	#Wait(..),
	collect,
	start,
	drive,
)

--- csharp pure
using System;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

// Runs 'body' until it pauses or returns. The body and the one that resumes it never run at the same time, and neither
// holds a thread while the other runs. A continuation that is never resumed is collected with what it holds.
public static ValueTask<R> Run<O, I, A, R>(
    Func<Func<O, Task<I>>, ValueTask<A>> body,
    Func<A, ValueTask<R>> done,
    Func<O, Func<I, ValueTask<R>>, ValueTask<R>> wait) =>
    new Suspendable<O, I, A>(body).Start(done, wait);

// collect returns the values that 'generator' passes to its function, as an array. The generator does not pause, so
// this is as fast as a loop.
public static async ValueTask<ImmutableArray<O>> Collect<O, A>(Func<Func<O, ValueTask>, ValueTask<A>> generator)
{
    var values = new List<O>();
    await generator(value =>
    {
        values.Add(value);
        return default;
    });
    return [.. values];
}

private abstract class Running
{
    // The task that started or resumed the coroutine, which waits while it runs.
    public Fiber Resumer;
}

// The body is a task of its own, so that it can be set aside at any depth.
private sealed class Suspendable<O, I, A> : Running
{
    private readonly Bubble home = Bubble.Current;
    private readonly Fiber fiber;
    // Completes when the body pauses.
    private TaskCompletionSource stopped;
    // Completes when the body is resumed, or null while it runs.
    private TaskCompletionSource<I> resumed;
    private O output;
    private A result;

    public Suspendable(Func<Func<O, Task<I>>, ValueTask<A>> body)
    {
        fiber = new Fiber(async () => result = await body(Pause)) { State = this };
    }

    private Task<I> Pause(O value)
    {
        var current = Fiber.Current?.State;
        while (current is Running running && running != this) current = running.Resumer?.State;
        if (current != this || resumed != null)
            throw new ProgramStoppedException("coroutines.start: 'pause' was called outside its coroutine.");
        output = value;
        resumed = new TaskCompletionSource<I>();
        var input = resumed.Task;
        stopped.SetResult();
        Bubble.Idle(home, input);
        return input;
    }

    public ValueTask<R> Start<R>(Func<A, ValueTask<R>> done, Func<O, Func<I, ValueTask<R>>, ValueTask<R>> wait) =>
        Continue(fiber.Start, done, wait);

    // Lets the body run until it pauses or returns.
    private async ValueTask<R> Continue<R>(
        Action go, Func<A, ValueTask<R>> done, Func<O, Func<I, ValueTask<R>>, ValueTask<R>> wait)
    {
        Resumer = Fiber.Current;
        stopped = new TaskCompletionSource();
        var paused = stopped.Task;
        go();
        // Who cancels the task that waits means the body, and hears from it when it has ended.
        using (Fiber.Cancellation.Register(fiber.Cancel))
            await Bubble.Idle(home, Task.WhenAny(paused, fiber.Ended));
        if (!paused.IsCompleted)
        {
            await fiber.Ended;
            return await done(result);
        }
        var used = 0;
        return await wait(output, input =>
        {
            if (Interlocked.Exchange(ref used, 1) != 0)
                throw new ProgramStoppedException("coroutines.start: a continuation can be resumed only once.");
            var source = resumed;
            resumed = null;
            return Continue(() => source.SetResult(input), done, wait);
        });
    }
}

--- i

// Step is where a coroutine has stopped: '#Done' with its result, or '#Wait' at a pause.
Step = [O, I, A] #Done[A] | #Wait[O, I, A]

#Done = [A](A)

// A #Wait holds what 'pause' received, and the function that continues the coroutine with an answer.
#Wait = [O, I, A](O, (I) -> Step[O, I, A])

// start runs 'body' until it calls the function that it receives, 'pause', or returns.
start = [O, I, A, N](body : ((O) -> I) <- (..N) -> A) -> Step[O, I, A] {
	run(
		body,
		(value : A) -> Step[O, I, A] { #Done(value) },
		(output : O, resume : (I) -> Step[O, I, A]) -> Step[O, I, A] { #Wait(output, resume) },
	)
}

// drive answers every pause of a coroutine with what 'answer' makes of its value, until it returns, and returns its
// result.
drive = [O, I, A, N](step : Step[O, I, A], answer : (O) <- (..N) -> I) -> A {
	step
	|> (#Done(value)) { value }
	 & (#Wait(output, resume)) { drive(resume(answer(output)), answer) }
}
