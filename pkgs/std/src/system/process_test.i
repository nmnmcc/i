// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(#None, #Some) = std/options,
	(#Process) = std/system/process,
	std/testing,
)

(
	arguments_and_variables_are_given,
	an_exit_is_no_result,
)

arguments_and_variables_are_given = () {
	process.fixed(arrays.of("x"), arrays.of(("HOME", "/h"), ("HOME", "/other")), () <- (process : #Process) {
		testing.equal(process.arguments(), arrays.of("x"))
		testing.equal((process.variable("HOME"), process.variable("NO")), (#Some("/h"), #None()))
	})
}

an_exit_is_no_result = () {
	stopped = testing.panics(() { process.fixed(arrays.of(), arrays.of(), () <- (process : #Process) { process.exit(3) }) })
	testing.equal(stopped, "process.fixed: the program asked to exit with status 3.")
}
