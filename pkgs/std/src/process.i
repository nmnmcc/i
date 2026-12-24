// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The process of the program: its arguments, its environment, and how it ends.

(
	std/arrays,
	(show) = std/core,
	(#None, #Some, Option) = std/options,
)

(
	#Process(..),
	arguments,
	variable,
	exit,
	fixed,
)

#Process = (
	arguments = () -> Array[String],
	variable  = (String) -> Option[String],
	exit      = (Int) -> Never,
)

// The arguments of the program after its name. 'i run' passes those that follow '--'.
arguments = () <- (process : #Process) -> Array[String] { process.arguments() }

// The value of an environment variable, if it is set.
variable = (name : String) <- (process : #Process) -> Option[String] { process.variable(name) }

// Ends the program at once with an exit status, without the cleanups of the functions that run. Prefer to return it from
// 'main', which lets every function finish.
exit = (status : Int) <- (process : #Process) -> Never { process.exit(status) }

// Runs 'body' with the given arguments and environment variables, as pairs of a name and a value. 'exit' stops the
// program with a message.
fixed = [A, N](arguments : Array[String], variables : Array[(String, String)], body : () <- (..N, #Process) -> A) -> A {
	body() <- (#Process(
		arguments = () -> Array[String] { arguments },
		variable  = (name : String) -> Option[String] { lookup(variables, name, 0) },
		exit      = (status : Int) -> Never { panic("process.fixed: the program asked to exit with status " <> show(status) <> ".") },
	))
}

lookup = (variables : Array[(String, String)], name : String, index : Int) -> Option[String] {
	arrays.get(variables, index) |> (#None()) { #None() } & (#Some(pair)) {
		pair.0 == name |> (#True()) { #Some(pair.1) } & (#False()) { lookup(variables, name, index + 1) }
	}
}
