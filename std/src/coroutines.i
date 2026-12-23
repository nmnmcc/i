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
using System.Runtime.ExceptionServices;
using System.Threading;
using I.Runtime;

// Runs 'body' until it pauses or returns.
public static R Run<O, I, A, R>(Func<Func<O, I>, A> body, Func<A, R> done, Func<O, Func<I, R>, R> wait)
{
    var fiber = new Fiber();
    R Next()
    {
        fiber.Wait();
        fiber.Error?.Throw();
        if (fiber.Ended) return done((A)fiber.Value);
        // The function that resumes holds 'once', so that the thread ends when nothing can resume it.
        var once = new Once(fiber);
        return wait((O)fiber.Value, input =>
        {
            once.Use();
            fiber.Resume(input);
            return Next();
        });
    }
    fiber.Start(() => body(output => (I)fiber.Pause(output)));
    return Next();
}

// The values that a generator passes to its function, as an array. The generator does not pause, so this is as fast
// as a loop.
public static O[] Collect<O, A>(Func<Action<O>, A> generator)
{
    var values = new List<O>();
    generator(values.Add);
    return values.ToArray();
}

// A coroutine runs on a thread of its own. Control moves between that thread and the one that resumes it, so the two
// never run at the same time.
private sealed class Fiber
{
    [ThreadStatic] private static Fiber current;

    private readonly SemaphoreSlim resumed = new(0);
    private readonly SemaphoreSlim paused = new(0);
    private Fiber parent;
    private bool abandoned;

    // What crosses: the output of a pause, the input of a resumption, or the result.
    public object Value;
    public bool Ended;
    public ExceptionDispatchInfo Error;

    public void Start(Func<object> body)
    {
        parent = current;
        var cancellation = global::I.Runtime.Cancellation.Current;
        var thread = new Thread(() =>
        {
            current = this;
            // The body is part of the task that started it, so it is cancelled with that task.
            global::I.Runtime.Cancellation.Current = cancellation;
            try
            {
                Value = body();
            }
            catch (Abandoned)
            {
                return;
            }
            catch (Exception e)
            {
                Error = ExceptionDispatchInfo.Capture(e);
            }
            Ended = true;
            paused.Release();
        }, 16 * 1024 * 1024) { IsBackground = true };
        thread.Start();
    }

    public void Wait() => paused.Wait();

    public void Resume(object value)
    {
        Value = value;
        parent = current;
        resumed.Release();
    }

    public object Pause(object value)
    {
        var running = current;
        while (running != null && running != this) running = running.parent;
        if (running == null) throw new ProgramStoppedException("'pause' was called outside its coroutine.");
        Value = value;
        paused.Release();
        resumed.Wait();
        if (abandoned) throw new Abandoned();
        return Value;
    }

    public void Abandon()
    {
        abandoned = true;
        resumed.Release();
    }
}

private sealed class Once
{
    private readonly Fiber fiber;
    private int used;

    public Once(Fiber fiber) => this.fiber = fiber;

    public void Use()
    {
        if (Interlocked.Exchange(ref used, 1) != 0)
            throw new ProgramStoppedException("A continuation can be resumed only once.");
        GC.SuppressFinalize(this);
    }

    ~Once()
    {
        if (used == 0) fiber.Abandon();
    }
}

// Unwinds the thread of a coroutine that can never be resumed.
private sealed class Abandoned : Exception
{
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
