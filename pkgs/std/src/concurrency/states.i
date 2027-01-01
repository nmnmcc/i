// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// State that changes while a function runs. It is a service, so the types show which functions can read or change
// it, and it lasts only as long as the 'run' that provides it:
//
//     (totals, last) = states.run(0, () <- (count : #State[Int]) {
//         arrays.map(arrays.of(1, 2, 3), (n) { count.update((total) { total + n }) })
//     })
//     // 'totals' is arrays.of(1, 3, 6), and 'last' is 6.
//
// Tasks that run at the same time can share a state. 'update' and 'modify' read and write it in one step, so no change
// is lost; 'get' followed by 'put' is two steps, between which another task can write.

(
	(#None, #Some, Option) = std/options,
)

(
	#State(..),
	cell,
	run,
	modify,
)

// cell calls 'body' with functions to read, replace and update a shared value that starts as 'initial'.
// It returns the result of 'body'.
cell : [S, A, N](initial : S, body : (() -> S, (S) -> (), ((S) -> S) -> S) <- (..N) -> A) <- (..N) -> A =
	@extern("i_p_cell", pure = #True())

// A #State is a value that functions read and change. 'run' provides one.
#State = [S](
	// Returns the value.
	get = () -> S,
	// Replaces the value.
	put = (S) -> (),
	// Stores what the function makes of the value, and returns it. Other tasks wait while the function runs, so it only
	// computes the next value.
	update = ((S) -> S) -> S,
)

// run runs 'body' with a state that starts as 'initial', and returns what 'body' returns and the final value.
run = [A, S, N](initial : S, body : () <- (..N, #State[S]) -> A) -> (A, S) {
	cell(initial, (read, write, change) -> (A, S) {
		result = body() <- (#State(get = read, put = write, update = change))
		(result, read())
	})
}

// modify changes the state and answers from what it was, in one step: 'change' gives the next value and the result. Use
// it where what to write depends on what is there, such as taking the next number or adding what is not yet present.
// Other tasks wait while 'change' runs, so it only computes.
modify = [A, S](change : (S) -> (S, A)) <- (state : #State[S]) -> A {
	none : Option[A] = #None()
	cell(none, (read, write, _) -> A {
		_ = state.update((before) -> S {
			(after, result) = change(before)
			write(#Some(result))
			after
		})
		read() |> (#Some(result)) { result } & (#None()) { panic("states.modify: 'update' did not call its function.") }
	})
}
