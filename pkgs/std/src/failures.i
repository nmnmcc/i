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
	or_panic,
)

--- C# pure
using System;
using System.Threading.Tasks;
using I.Runtime;

private sealed class Escaped : FailureException
{
    public readonly object Tag;
    public readonly object Value;

    public Escaped(object tag, object value) : base("A failure was raised outside the 'catch' that handles it.")
    {
        Tag = tag;
        Value = value;
    }
}

// Runs 'body' with a function that does not return: calling it ends 'body', and 'handle' receives the value.
public static async ValueTask<R> Escape<E, X, R>(Func<Func<E, X>, ValueTask<R>> body, Func<E, ValueTask<R>> handle)
{
    var tag = new object();
    var returned = false;
    try
    {
        return await body(value => throw (returned
            ? new ProgramStoppedException("A failure was raised after the 'catch' that handles it returned.")
            : (Exception)new Escaped(tag, value)));
    }
    catch (Escaped e) when (ReferenceEquals(e.Tag, tag))
    {
        returned = true;
        return await handle((E)e.Value);
    }
    finally
    {
        returned = true;
    }
}

--- i
// Calls the '#Fail' service of the caller, which does not return.
raise = [E](error : E) <- (fail : #Fail[E]) {
	// A call in tail position would leave no trace of where the failure was raised, which a test reports.
	ended = fail.raise(error)
	ended
}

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
