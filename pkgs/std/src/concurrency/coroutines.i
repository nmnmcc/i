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
	Step,
	#Done(..),
	#Wait(..),
	collect,
	start,
	drive,
)

// collect returns the values that the generator passes to its function, in order.
collect : [A, B, N](body : ((A) -> ()) <- (..N) -> B) <- (..N) -> Array[A] = @extern("i_p_collect", pure = #True())

run : [O, I, A, R, N](((O) -> I) <- (..N) -> A, (A) -> R, (O, (I) -> R) -> R) <- (..N) -> R =
	@extern("i_p_coroutine", pure = #True())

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
