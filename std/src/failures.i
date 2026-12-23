// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Failures [5.5].

(
	(#Error, #Ok) = std/results,
)

(
	raise,
	catch,
	ensure,
)

--- C#
using System;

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
public static R Escape<E, X, R>(Func<Func<E, X>, R> body, Func<E, R> handle)
{
    var tag = new object();
    try
    {
        return body(value => throw new Escaped(tag, value));
    }
    catch (Escaped e) when (ReferenceEquals(e.Tag, tag))
    {
        return handle((E)e.Value);
    }
}

// Runs 'cleanup' after 'body', also when a failure leaves 'body' or its task is cancelled. A program that stops runs no
// more code, so these are the only exceptions that 'cleanup' sees.
public static R Protect<R>(Func<R> body, Action cleanup)
{
    R result;
    try
    {
        result = body();
    }
    catch (Exception e) when (e is Escaped or OperationCanceledException)
    {
        // The cleanup of a cancelled task can wait, so it must not be cancelled in turn.
        var cancellation = global::I.Runtime.Cancellation.Current;
        global::I.Runtime.Cancellation.Current = default;
        try
        {
            cleanup();
        }
        finally
        {
            global::I.Runtime.Cancellation.Current = cancellation;
        }
        throw;
    }
    cleanup();
    return result;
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

// Runs 'cleanup' after 'body', whether 'body' returns or raises. The result is that of 'body'. It is how a resource is
// released:
//
//     connection = open()
//     ensure(() { use(connection) }, () { close(connection) })
//
// 'cleanup' does not run when the program stops, or when 'body' is a coroutine that is never resumed.
ensure = [A, N, M](body : () <- (..N) -> A, cleanup : () <- (..M) -> ()) -> A { protect(body, cleanup) }
