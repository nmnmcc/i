// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// A value that a task inherits from its parent, such as the span that runs.

(
	#Local(..),
	new,
)

// A #Local has a value for each task. A nested call can temporarily replace it.
#Local = [A](
	// Returns the innermost value of this task, or the initial value.
	get = () -> A,
	// Uses a value for one call and the tasks that it starts.
	run = [B, N](A, () <- (..N) -> B) <- (..N) -> B,
)

scoped : (Any) -> Any = @extern("i_p_scoped", pure = #True())
value_of : [A](Any) -> A = @extern("i_p_value_of", pure = #True())
run_with_value : [B, M](Any, Any, () <- (..M) -> B) <- (..M) -> B = @extern("i_p_run_with_value", pure = #True())

// new makes an independent value. Only the two operations of the same type can use its key.
new = [A](initial : A) -> #Local[A] {
	key = scoped(initial)
	#Local(
		get = () -> A { value_of[A](key) },
		run = [B, N](value : A, body : () <- (..N) -> B) -> B { run_with_value(key, value, body) },
	)
}
