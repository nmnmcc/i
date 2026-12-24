// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Failures [5.5].

(
	(show) = std/core,
	(#Error, #Ok) = std/results,
)

(
	raise,
	catch,
	ensure,
	or_panic,
)

--- C#
using System;
using System.Threading.Tasks;
using I.Runtime;

private sealed class Escaped : Exception
{
    public readonly object Tag;
    public readonly object Value;

    public Escaped(object tag, object value) : base("A failure was raised after the 'catch' that handles it returned.")
    {
        Tag = tag;
        Value = value;
    }
}

// Runs 'body' with a function that does not return: calling it ends 'body', and 'handle' receives the value.
public static async ValueTask<R> Escape<E, X, R>(Func<Func<E, X>, ValueTask<R>> body, Func<E, ValueTask<R>> handle)
{
    var tag = new object();
    try
    {
        return await body(value => throw new Escaped(tag, value));
    }
    catch (Escaped e) when (ReferenceEquals(e.Tag, tag))
    {
        return await handle((E)e.Value);
    }
}

// Runs 'cleanup' after 'body', also when a failure leaves 'body' or its task is cancelled. A program that stops runs no
// more code, so these are the only exceptions that 'cleanup' sees.
public static async ValueTask<R> Protect<R>(Func<ValueTask<R>> body, Func<ValueTask> cleanup)
{
    R result;
    try
    {
        result = await body();
    }
    catch (Exception e) when (e is Escaped or OperationCanceledException)
    {
        await Shielded(cleanup);
        throw;
    }
    await Shielded(cleanup);
    // Whoever cancelled the task meanwhile does not want the result any more.
    Fiber.Current.ThrowIfCancelled();
    return result;
}

// Runs 'cleanup' to its end, also when its task is cancelled before or meanwhile.
private static async ValueTask Shielded(Func<ValueTask> cleanup)
{
    var task = Fiber.Current;
    var before = task.Shielded;
    task.Shielded = true;
    try
    {
        await cleanup();
    }
    finally
    {
        task.Shielded = before;
    }
}

--- i
// Calls the '#Fail' service of the caller, which does not return.
raise = [E](error : E) <- (fail : #Fail[E]) { fail.raise(error) }

// Runs 'body'. The result is '#Ok' with its value, or '#Error' with what it raised.
catch = [A, E, N](body : () <- (..N, #Fail[E]) -> A) -> #Ok[A] | #Error[E] {
	escape(
		(exit : (E) -> Never) -> #Ok[A] | #Error[E] { #Ok(body() <- (#Fail(raise = exit))) },
		(error : E) -> #Ok[A] | #Error[E] { #Error(error) },
	)
}

// Runs 'body', and stops the program with what it raises. It is for a failure that nothing can answer any more, such as
// one that happens after a part of a response has been sent; in a server, only that request fails.
or_panic = [A, E, N](body : () <- (..N, #Fail[E]) -> A) -> A {
	catch(body) |> (#Ok(value)) { value } & (#Error(error)) { panic(show(error)) }
}

// Runs 'cleanup' after 'body', whether 'body' returns or raises. The result is that of 'body'. It is how a resource is
// released:
//
//     connection = open()
//     ensure(() { use(connection) }, () { close(connection) })
//
// 'cleanup' does not run when the program stops, or when 'body' is a coroutine that is never resumed.
ensure = [A, N, M](body : () <- (..N) -> A, cleanup : () <- (..M) -> ()) -> A { protect(body, cleanup) }
