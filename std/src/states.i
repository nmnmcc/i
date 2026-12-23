// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// State that changes while a function runs. It is a service, so the types show which functions can read or change
// it, and it lasts only as long as the 'run' that provides it:
//
//     (result, total) = states.run(0, () <- (count : #State[Int]) {
//         arrays.each(arrays.of(1, 2, 3), (n : Int) { count.put(count.get() + n) })
//     })

(
	#State(..),
	run,
	cell,
)

--- C#
using System;

public static R Cell<T, R>(T initial, Func<Func<T>, Action<T>, R> body)
{
    var value = initial;
    return body(() => value, next => value = next);
}

--- i
// The region also defines 'cell(initial, body)', which calls 'body' with a function that reads a variable and one that
// sets it. 'run' provides the same two functions as a service; use it unless you are writing a service of your own.

#State = [S](get = () -> S, put = (S) -> ())

// Runs 'body' with a state that starts as 'initial'. The result is that of 'body' and the final state.
run = [A, S, N](initial : S, body : () <- (..N, #State[S]) -> A) -> (A, S) {
	cell(initial, (read : () -> S, write : (S) -> ()) -> (A, S) {
		result = body() <- (#State(get = read, put = write))
		(result, read())
	})
}
