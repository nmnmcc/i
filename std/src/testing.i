// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Assertions, for the functions that 'i test' runs: every top-level function whose name starts with 'test_'. A
// failed assertion stops the test with a message and the place of the call.

(
	(show) = std/core,
	(#Error, #Ok) = std/results,
	(catch) = std/failures,
)
(equal, not_equal, check, fail, raises)

// The two values are equal by '=='.
equal = <A>(actual : A, expected : A) -> () {
	actual == expected |> (#True()) { () } & (#False()) {
		panic("Expected " <> show(expected) <> ", but got " <> show(actual) <> ".")
	}
}

not_equal = <A>(actual : A, unwanted : A) -> () {
	actual != unwanted |> (#True()) { () } & (#False()) { panic("Did not expect " <> show(actual) <> ".") }
}

// The condition is true.
check = (condition : Bool, message : String) -> () {
	condition |> (#True()) { () } & (#False()) { panic(message) }
}

// Stops the test.
fail = (message : String) -> Never { panic(message) }

// 'body' raises a failure. The result is what it raised.
raises = <A, E>(body : () <- (#Fail(E)) -> A) -> E {
	catch(body) |> (#Error(error)) { error } & (#Ok(value)) {
		panic("Expected a failure, but got " <> show(value) <> ".")
	}
}
