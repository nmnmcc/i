// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The process of the program: its arguments, its environment, and how it ends. '#Process' is the service that has them,
// and 'main' receives 'live'. A test provides 'fixed'.
//
//     port = () <- (process : #Process) -> String { options.default_value(process.variable("PORT"), "8080") }

(
	std/collections/arrays,
	(show) = std/core,
	(csharp) = std/languages,
	(Option) = std/options,
)

(
	#Process(..),
	live,
	fixed,
)

--- csharp
using System;
using System.Threading.Tasks;

public static string[] CommandLine() => global::I.Runtime.Runtime.Arguments;

public static Option<string> EnvironmentValue(string name) =>
    Environment.GetEnvironmentVariable(name) is string value ? new Some<string>(value) : new None();

public static void Terminate(long status) => Environment.Exit(checked((int)status));

--- i
// A #Process is the process of a program: what it was started with, and how it ends.
#Process = (
	// The arguments of the program after its name. 'i run' passes those that follow '--'.
	arguments = () -> Array[String],
	// The value of an environment variable, if it is set.
	variable = (String) -> Option[String],
	// Ends the program at once with an exit status, without the cleanups of the functions that run. Prefer to return it
	// from 'main', which lets every function finish.
	exit = (Int) -> Never,
)

// live returns the process that runs the program.
live = () <- (foreign : #Foreign) -> #Process {
	#Process(
		arguments = () { command_line() <- (foreign) },
		variable  = (name) { environment_value(name) <- (foreign) },
		exit = (status) {
			terminate(status) <- (foreign)
			panic("process.exit: the program did not end.")
		},
	)
}

// fixed runs 'body' with a process that has these arguments and environment variables, which are pairs of a name and a
// value, of which the first of each name counts. Its 'exit' panics with the status.
fixed = [A, N](arguments : Array[String], variables : Array[(String, String)], body : () <- (..N, #Process) -> A) -> A {
	body() <- (#Process(
		arguments = () { arguments },
		variable = (name) {
			arrays.find(variables, ((other, _)) { other == name }) |> options.map(((_, value)) { value })
		},
		exit = (status) { panic("process.fixed: the program asked to exit with status " <> show(status) <> ".") },
	))
}
