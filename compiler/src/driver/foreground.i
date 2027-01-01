// SPDX-License-Identifier: GPL-3.0-or-later

// A foreground program owns the terminal and handles its own interrupts.

(
	(#Fault, fail_here) = compiler/faults,
	(#Command) = std/system/commands,
)

(
	run,
)

start : (String, String, Array[String]) -> Int = @extern("i_tool_foreground")

// run lets the caller interrupt a program by sending a signal to i.
run = (cmd : #Command) <- (_ : #Foreign, _ : #Fail[#Fault]) -> Int {
	status = start(cmd.program, options.default_value(cmd.directory, ""), cmd.arguments)
	@if(status < 0, fail_here("", "Cannot run " <> cmd.program <> "."), status)
}
