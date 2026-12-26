// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The process of the program: its arguments, its environment, and how it ends. '#Process' is the service that has them,
// and 'main' receives 'live'.

(
	std/arrays,
	(show) = std/core,
	(#None, #Some, Option) = std/options,
)

(
	#Process(..),
	live,
	fixed,
)

--- C#
using System;
using System.Threading.Tasks;

public static string[] CommandLine() => global::I.Runtime.Runtime.Arguments;

public static ValueTask<R> EnvironmentValue<R>(string name, Func<string, ValueTask<R>> some, Func<ValueTask<R>> none)
{
    var value = Environment.GetEnvironmentVariable(name);
    return value == null ? none() : some(value);
}

public static void Terminate(long status) => Environment.Exit(checked((int)status));

--- i
#Process = (
	// The arguments of the program after its name. 'i run' passes those that follow '--'.
	arguments = () -> Array[String],
	// The value of an environment variable, if it is set.
	variable = (String) -> Option[String],
	// Ends the program at once with an exit status, without the cleanups of the functions that run. Prefer to return it
	// from 'main', which lets every function finish.
	exit = (Int) -> Never,
)

// The process that runs the program.
live = () <- (foreign : #Foreign) -> #Process {
	#Process(
		arguments = () -> Array[String] { command_line() <- (foreign) },
		variable = (name : String) -> Option[String] {
			environment_value(name, (value : String) -> Option[String] { #Some(value) }, () -> Option[String] { #None() }) <- (foreign)
		},
		exit = (status : Int) -> Never {
			terminate(status) <- (foreign)
			panic("process.exit: the program did not end.")
		},
	)
}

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
