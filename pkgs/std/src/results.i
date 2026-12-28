// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Outcomes that succeed with a value or fail with an error. 'catch' produces them, and 'or_raise' turns a failed one
// back into a failure. A function raises its failures, and returns a 'Result' only where the outcome is data that the
// caller keeps or combines.
//
//     catch(() { files.read("port.txt") }) |> results.default_value("8080")

(
	std/collections/arrays,
	(show) = std/core,
	(#None, #Some, Option) = std/options,
)

(
	Result,
	#Ok(..),
	#Error(..),
	is_ok,
	is_error,
	or_panic,
	error_or_panic,
	default_value,
	default_with,
	map,
	map_error,
	flat_map,
	to_option,
	from_option,
	or_raise,
	collect,
)

// Result is the outcome of what can fail: '#Ok' with its value, or '#Error' with why it failed.
Result = [A, E] #Ok[A] | #Error[E]

#Ok = [A](A)
#Error = [E](E)

// is_ok reports whether the result is a success.
is_ok : [A, E](Result[A, E]) -> Bool = (#Ok(_)) { #True() } & (#Error(_)) { #False() }

// is_error reports whether the result is a failure.
is_error : [A, E](Result[A, E]) -> Bool = (#Ok(_)) { #False() } & (#Error(_)) { #True() }

// or_panic returns the value of a success. A failure stops the program.
or_panic : [A, E](Result[A, E]) -> A =
	  (#Ok(value)) { value }
	& (#Error(error)) { panic("results.or_panic: the result is an error: " <> show(error)) }

// error_or_panic returns the error of a failure. A success stops the program.
error_or_panic : [A, E](Result[A, E]) -> E =
	(#Ok(_)) { panic("results.error_or_panic: the result is a success.") } & (#Error(error)) { error }

// default_value returns the value of a success, or 'value' for a failure.
default_value = [A, E](result : Result[A, E], value : A) -> A {
	result |> (#Ok(found)) { found } & (#Error(_)) { value }
}

// default_with returns the value of a success, or what 'recover' makes of the error of a failure.
default_with = [A, E, N](result : Result[A, E], recover : (E) <- (..N) -> A) -> A {
	result |> (#Ok(found)) { found } & (#Error(error)) { recover(error) }
}

// map returns the result with what 'change' makes of the value of a success.
map = [A, B, E, N](result : Result[A, E], change : (A) <- (..N) -> B) -> Result[B, E] {
	result |> (#Ok(value)) { #Ok(change(value)) } & (#Error(error)) { #Error(error) }
}

// map_error returns the result with what 'change' makes of the error of a failure.
map_error = [A, E, F, N](result : Result[A, E], change : (E) <- (..N) -> F) -> Result[A, F] {
	result |> (#Ok(value)) { #Ok(value) } & (#Error(error)) { #Error(change(error)) }
}

// flat_map returns what 'next', which can also fail, makes of the value of a success.
flat_map = [A, B, E, N](result : Result[A, E], next : (A) <- (..N) -> Result[B, E]) -> Result[B, E] {
	result |> (#Ok(value)) { next(value) } & (#Error(error)) { #Error(error) }
}

// to_option returns the value of a success, and forgets why a failure failed.
to_option : [A, E](Result[A, E]) -> Option[A] = (#Ok(value)) { #Some(value) } & (#Error(_)) { #None() }

// from_option returns a success with the value of 'option', or a failure with 'error' if there is none.
from_option = [A, E](option : Option[A], error : E) -> Result[A, E] {
	option |> (#Some(value)) { #Ok(value) } & (#None()) { #Error(error) }
}

// or_raise returns the value of a success, and raises the error of a failure to the caller.
or_raise = [A, E](result : Result[A, E]) <- (fail : #Fail[E]) -> A {
	result |> (#Ok(value)) { value } & (#Error(error)) { fail.raise(error) }
}

// collect returns all the values, if every result succeeded, and otherwise the first error.
collect = [A, E](results : Array[Result[A, E]]) -> Result[Array[A], E] {
	arrays.find(results, is_error)
	|> (#Some(failed)) { #Error(error_or_panic(failed)) }
	 & (#None()) { #Ok(arrays.map(results, or_panic)) }
}
