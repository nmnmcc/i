// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// State that changes while a function runs. It is a service, so the types show which functions can read or change
// it, and it lasts only as long as the 'run' that provides it:
//
//     (result, total) = states.run(0, () <- (count : #State[Int]) {
//         arrays.each(arrays.of(1, 2, 3), (n : Int) { count.update((total : Int) { total + n }) })
//     })
//
// Tasks that run at the same time can share a state. 'update' and 'modify' read and write it in one step, so no change
// is lost; 'get' followed by 'put' is two steps, between which another task can write.

(
	(#None, #Some, Option) = std/options,
)

(
	#State(..),
	run,
	modify,
	cell,
)

--- C#
using System;

// 'put' and 'update' exclude each other, so no change is lost when tasks share the variable. A value of i is a
// reference or a number of at most 64 bits, which .NET reads in one step, so reading takes no lock.
public static R Cell<T, R>(T initial, Func<Func<T>, Action<T>, Func<Func<T, T>, T>, R> body)
{
    var gate = new object();
    var value = initial;
    return body(
        () => value,
        next => { lock (gate) value = next; },
        change => { lock (gate) return value = change(value); });
}

--- i
// The region also defines 'cell(initial, body)', which calls 'body' with functions that read a variable, set it, and
// change it. 'run' provides the same functions as a service; use it unless you are writing a service of your own.

// 'update' stores what the function makes of the value and returns it. Other tasks wait while the function runs, so it
// only computes the next value.
#State = [S](get = () -> S, put = (S) -> (), update = ((S) -> S) -> S)

// Runs 'body' with a state that starts as 'initial'. The result is that of 'body' and the final state.
run = [A, S, N](initial : S, body : () <- (..N, #State[S]) -> A) -> (A, S) {
	cell(initial, (read : () -> S, write : (S) -> (), change : ((S) -> S) -> S) -> (A, S) {
		result = body() <- (#State(get = read, put = write, update = change))
		(result, read())
	})
}

// Changes the state and answers from what it was, in one step: 'change' gives the next value and the result. Use it
// where what to write depends on what is there, such as taking the next number or adding what is not yet present.
modify = [A, S](change : (S) -> (S, A)) <- (state : #State[S]) -> A {
	cell(#None(), (read : () -> Option[A], write : (Option[A]) -> (), _ : ((Option[A]) -> Option[A]) -> Option[A]) -> A {
		_ = state.update((before : S) -> S {
			(after, result) = change(before)
			write(#Some(result))
			after
		})
		read() |> (#Some(result)) { result } & (#None()) { panic("states: 'update' did not call its function.") }
	})
}
