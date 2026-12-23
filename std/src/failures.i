// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Failures [5.5].

(
	(#Ok, #Error) = std/results,
)
(raise, catch)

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

--- i
// Calls the '#Fail' service of the caller, which does not return.
raise = <E>(error : E) <- (fail : #Fail(E)) { fail.raise(error) }

// Runs 'body'. The result is '#Ok' with its value, or '#Error' with what it raised.
catch = <A, E, N>(body : () <- (..N, #Fail(E)) -> A) -> #Ok(A) | #Error(E) {
	escape(
		(exit : (E) -> Never) -> #Ok(A) | #Error(E) { #Ok(body() <- (#Fail(raise = exit))) },
		(error : E) -> #Ok(A) | #Error(E) { #Error(error) })
}
