// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Outcomes that succeed with a value or fail with an error. 'catch' produces them, and 'or_raise' turns a failed
// one back into a failure.

(
	std/arrays,
	(show) = std/core,
	(Option, #Some, #None) = std/options,
)
(Result, #Ok(..), #Error(..), is_ok, is_error, get, get_error, default_value, default_with, map, map_error, bind, to_option, of_option, or_raise, collect)

#Ok(A) = (A)
#Error(E) = (E)
Result(A, E) = #Ok(A) | #Error(E)

is_ok = <A, E>(result : Result(A, E)) -> Bool {
	result |> (#Ok(_)) { #True() } & (#Error(_)) { #False() }
}

is_error = <A, E>(result : Result(A, E)) -> Bool {
	result |> (#Ok(_)) { #False() } & (#Error(_)) { #True() }
}

// The value of a success. A failure stops the program.
get = <A, E>(result : Result(A, E)) -> A {
	result |> (#Ok(value)) { value } & (#Error(error)) { panic("results.get: the result is an error: " <> show(error)) }
}

// The error of a failure. A success stops the program.
get_error = <A, E>(result : Result(A, E)) -> E {
	result |> (#Ok(_)) { panic("results.get_error: the result is a success.") } & (#Error(error)) { error }
}

// The value of a success, or the given one.
default_value = <A, E>(result : Result(A, E), value : A) -> A {
	result |> (#Ok(found)) { found } & (#Error(_)) { value }
}

// The value of a success, or what 'recover' makes of the error.
default_with = <A, E, N>(result : Result(A, E), recover : (E) <- (..N) -> A) -> A {
	result |> (#Ok(found)) { found } & (#Error(error)) { recover(error) }
}

// Applies 'change' to the value of a success.
map = <A, B, E, N>(result : Result(A, E), change : (A) <- (..N) -> B) -> Result(B, E) {
	result |> (#Ok(value)) { #Ok(change(value)) } & (#Error(error)) { #Error(error) }
}

// Applies 'change' to the error of a failure.
map_error = <A, E, F, N>(result : Result(A, E), change : (E) <- (..N) -> F) -> Result(A, F) {
	result |> (#Ok(value)) { #Ok(value) } & (#Error(error)) { #Error(change(error)) }
}

// Applies 'next', which can also fail, to the value of a success.
bind = <A, B, E, N>(result : Result(A, E), next : (A) <- (..N) -> Result(B, E)) -> Result(B, E) {
	result |> (#Ok(value)) { next(value) } & (#Error(error)) { #Error(error) }
}

// The value of a success, forgetting why a failure failed.
to_option = <A, E>(result : Result(A, E)) -> Option(A) {
	result |> (#Ok(value)) { #Some(value) } & (#Error(_)) { #None() }
}

// A success with the value of the option, or a failure with the given error.
of_option = <A, E>(option : Option(A), error : E) -> Result(A, E) {
	option |> (#Some(value)) { #Ok(value) } & (#None()) { #Error(error) }
}

// The value of a success. A failure is raised to the caller.
or_raise = <A, E>(result : Result(A, E)) <- (fail : #Fail(E)) -> A {
	result |> (#Ok(value)) { value } & (#Error(error)) { fail.raise(error) }
}

// All the values, if every result succeeded, and otherwise the first error.
collect = <A, E>(results : Array(Result(A, E))) -> Result(Array(A), E) {
	arrays.find(results, (result : Result(A, E)) -> Bool { is_error(result) })
	|> (#Some(failed)) { #Error(get_error(failed)) }
	& (#None()) { #Ok(arrays.map(results, (result : Result(A, E)) -> A { get(result) })) }
}
