// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Failures [5.5]: how a function says that it cannot do what it was asked, and how its caller answers. A failure is a
// value of any type, and '#Fail' names that type in the type of a function.
//
//     catch(() { @if(port > 0, port, raise("no port")) }) // #Ok(port), or #Error("no port")

(
	(show) = std/core,
	(#Error, #Ok, Result) = std/results,
)

(
	raise,
	catch,
	or_panic,
)

attempt = [A, E, N](body : ((E) -> Never) <- (..N) -> A) -> Result[A, E] { handle(body, #Ok, #Error) }

handle : [A, E, B, N](body : ((E) -> Never) <- (..N) -> A, success : (A) -> B, failure : (E) -> B) <- (..N) -> B =
	@extern("i_p_handle", pure = #True())

// raise raises 'error' with the '#Fail' service of the caller, so it does not return.
raise = [E](error : E) <- (fail : #Fail[E]) -> Never {
	// A call in tail position would leave no trace of where the failure was raised, which a test reports.
	ended = fail.raise(error)
	ended
}

// catch runs 'body'. The result is '#Ok' with its value, or '#Error' with what it raised.
catch = [A, E, N](body : () <- (..N, #Fail[E]) -> A) -> Result[A, E] {
	attempt((exit : (E) -> Never) -> A { body() <- (#Fail(raise = exit)) })
}

// or_panic runs 'body', and stops the program with what it raises. It is for a failure that nothing can answer any
// more, such as one that happens after a part of a response has been sent; in a server, only that request fails.
or_panic = [A, E, N](body : () <- (..N, #Fail[E]) -> A) -> A {
	catch(body) |> (#Ok(value)) { value } & (#Error(error)) { panic(show(error)) }
}
