// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(#Scope) = std/concurrency/scopes,
	std/concurrency/tasks,
	(if, show) = std/core,
	std/data/encoding,
	std/data/strings,
	(#None, #Some) = std/options,
	(#Clock) = std/system/clock,
	std/system/commands,
	(#Files) = std/system/files,
	(#Process) = std/system/process,
	std/testing,
)

(
	a_program_receives_its_arguments_as_they_are,
	input_is_what_a_program_reads,
	a_status_other_than_0_fails_output,
	a_program_that_is_not_there_is_not_started,
	a_name_is_not_looked_for_in_the_current_directory,
	a_program_has_a_directory_and_variables,
	a_cancelled_program_is_asked_to_end,
	what_a_program_has_started_ends_with_its_scope,
	a_running_program_is_talked_to,
	a_running_program_that_reads_no_more_refuses_input,
	a_handle_still_tells_after_its_scope,
	status_runs_with_the_console,
	fixed_commands_run_nothing,
	programs_run_on_windows,
	a_batch_file_is_not_a_program,
	a_program_is_cancelled_on_windows,
)

// What a test that runs programs can raise.
TestFailure = commands.CommandError | files.FileError | String

// Runs 'body' with the computer, where it has the programs of Unix.
on_unix = (body : () <- (commands.#Commands, #Files, #Clock, #Process, #Scope, #Fail[TestFailure]) -> ()) {
	testing.real(() <- (runner : commands.#Commands, files : #Files, clock : #Clock, process : #Process) {
		@if(process.variable("OS") == #Some("Windows_NT"), testing.skip("It needs the programs of Unix."), ())
		scopes.run(() { body() <- (runner, files, clock, process) })
	})
}

// Runs 'body' with the computer, where it is Windows.
on_windows = (body : () <- (commands.#Commands, #Files, #Clock, #Scope, #Fail[TestFailure]) -> ()) {
	testing.real(() <- (runner : commands.#Commands, files : #Files, clock : #Clock, process : #Process) {
		@if(process.variable("OS") == #Some("Windows_NT"), (), testing.skip("It needs Windows."))
		scopes.run(() { body() <- (runner, files, clock) })
	})
}

shell = (script : String) -> commands.#Command { commands.command("sh", "-c", script) }

a_program_receives_its_arguments_as_they_are = () {
	on_unix(() <- (_ : commands.#Commands) {
		printed = commands.output(commands.command("printf", "%s|", "a b", "$HOME", "x;y", "\"q\"", ""))
		testing.equal(printed, "a b|$HOME|x;y|\"q\"||")
	})
}

input_is_what_a_program_reads = () {
	on_unix(() <- (_ : commands.#Commands) {
		finished = commands.run(commands.command("cat"), "é\nb")
		testing.equal(finished, commands.#Finished(status = 0, output = "é\nb", errors = ""))
		long = strings.repeat("line\n", 100000)
		testing.equal(commands.output(commands.command("cat"), long), long)
		// A program that does not read all of its input is no failure.
		testing.equal(commands.output(shell("echo done"), long), "done\n")
	})
}

a_status_other_than_0_fails_output = () {
	on_unix(() <- (_ : commands.#Commands) {
		failing = shell("echo bad >&2; echo good; exit 3")
		testing.equal(commands.run(failing), commands.#Finished(status = 3, output = "good\n", errors = "bad\n"))
		testing.equal(
			testing.raises(() { commands.output(failing) }),
			commands.#Exited(command = failing, status = 3, errors = "bad\n"),
		)
	})
}

a_program_that_is_not_there_is_not_started = () {
	testing.real(() <- (_ : commands.#Commands) {
		name = "i-has-no-such-program"
		found = testing.raises(() { commands.run(commands.command(name)) })
		testing.equal(found, commands.#NotStarted(program = name, message = "'" <> name <> "' is not in a directory of PATH."))
	})
}

a_name_is_not_looked_for_in_the_current_directory = () {
	on_unix(() <- (files : #Files, _ : #Scope) {
		directory = files.temporary_directory()
		files.write(directory <> "/i-test-hello", "#!/bin/sh\necho hello\n")
		_ = commands.run(commands.command("chmod", "+x", directory <> "/i-test-hello"))
		there = (command : commands.#Command) -> commands.#Command {
			commands.#Command(..command, directory = #Some(directory))
		}
		testing.equal(commands.output(there(commands.command("./i-test-hello"))), "hello\n")
		testing.equal(
			testing.raises(() { commands.run(there(commands.command("i-test-hello"))) }),
			commands.#NotStarted(program = "i-test-hello", message = "'i-test-hello' is not in a directory of PATH."),
		)
	})
}

a_program_has_a_directory_and_variables = () {
	on_unix(() <- (files : #Files, _ : #Scope) {
		directory = files.temporary_directory()
		command = commands.#Command(
			..shell("echo \"$I_TEST\"; ls"),
			directory = #Some(directory),
			variables = arrays.of(("I_TEST", "a value")),
		)
		files.write(directory <> "/only", "")
		testing.equal(commands.output(command), "a value\nonly\n")
	})
}

a_cancelled_program_is_asked_to_end = () {
	on_unix(() <- (files : #Files, clock : #Clock, _ : #Scope) {
		directory = files.temporary_directory()
		script = "trap 'echo asked > asked; exit' TERM; echo ready > ready; sleep 30 & wait"
		command = commands.#Command(..shell(script), directory = #Some(directory))
		started = clock.ticks()
		ran = tasks.start(() { commands.run(command) })
		wait_for_file(directory <> "/ready")
		ran.cancel()
		testing.equal(files.read(directory <> "/asked"), "asked\n")
		took = clock.ticks() - started
		testing.check(took < 20000, "It took " <> show(took) <> " ms to end, although it was asked to.")
	})
}

what_a_program_has_started_ends_with_its_scope = () {
	on_unix(() <- (_ : commands.#Commands, clock : #Clock, _ : #Scope) {
		check = (script : String, waits : Bool) {
			sleeper = scopes.run(() {
				running = commands.start(shell(script))
				line = running.read_line()
				@if(waits, (), {
					_ = running.wait()
					()
				})
				line
			})
			sleeper
			|> (#Some(id)) { testing.check(has_ended(id, attempts = 500), "The process " <> id <> " still runs.") }
			 & (#None()) { testing.fail("There is no process.") }
		}
		check("sleep 30 & echo $!; wait", waits = #True())
		// Also when the program itself has ended.
		check("sleep 30 & echo $!", waits = #False())
		started = clock.ticks()
		left = commands.output(shell("sleep 30 >/dev/null 2>&1 & echo $!"))
		took = clock.ticks() - started
		testing.check(took < 20000, "'output' took " <> show(took) <> " ms, held up by what the program left behind.")
		testing.equal(commands.status(shell("kill " <> strings.trim(left))), 0)
	})
}

// Whether a process is gone, which can take a moment after it has been ended.
has_ended = (id : String, attempts : Int) <- (_ : commands.#Commands, clock : #Clock) -> Bool {
	is_gone = commands.run(shell("kill -0 " <> id <> " 2>/dev/null && ! grep -q ') Z ' /proc/" <> id <> "/stat 2>/dev/null")).status != 0
	@if(is_gone || attempts == 0, is_gone, {
		clock.sleep(10)
		has_ended(id, attempts - 1)
	})
}

wait_for_file = (path : String) <- (files : #Files, clock : #Clock) -> () {
	@if(files.exists(path), (), {
		clock.sleep(10)
		wait_for_file(path)
	})
}

a_running_program_is_talked_to = () {
	on_unix(() <- (_ : commands.#Commands, _ : #Scope) {
		running = commands.start(commands.command("cat"))
		running.write("a\n")
		testing.equal(running.read_line(), #Some("a"))
		running.write(encoding.to_utf8("é\r\nlast"))
		testing.equal(running.read_line(), #Some("é"))
		running.close()
		testing.equal((running.read_line(), running.read_line()), (#Some("last"), #None()))
		testing.equal((running.wait(), running.errors()), (0, ""))
	})
}

a_running_program_that_reads_no_more_refuses_input = () {
	on_unix(() <- (_ : commands.#Commands, _ : #Scope) {
		running = commands.start(shell("echo oops >&2; exit 4"))
		testing.equal(running.wait(), 4)
		testing.equal(testing.raises(() { running.write("x") }), commands.#Closed())
		testing.equal(running.errors(), "oops\n")
		testing.equal(running.read(), #None())
	})
}

a_handle_still_tells_after_its_scope = () {
	on_unix(() <- (_ : commands.#Commands) {
		running = scopes.run(() { commands.start(commands.command("cat")) })
		testing.equal(running.wait(), 143)
		testing.equal((running.read(), running.read_line(), running.errors()), (#None(), #None(), ""))
		testing.equal(testing.raises(() { running.write("x") }), commands.#Closed())
		running.close()
		running.kill()
	})
}

status_runs_with_the_console = () {
	on_unix(() <- (_ : commands.#Commands) {
		testing.equal((commands.status(commands.command("true")), commands.status(commands.command("false"))), (0, 1))
	})
}

fixed_commands_run_nothing = () {
	commands.fixed((command, input) {
		commands.#Finished(status = 0, output = command.program <> "\n" <> input <> "\n", errors = "e")
	}, () <- (_ : commands.#Commands) {
		scopes.run(() {
			testing.equal(
				commands.run(commands.command("git"), "i"),
				commands.#Finished(status = 0, output = "git\ni\n", errors = "e"),
			)
			running = commands.start(commands.command("git"))
			testing.equal((running.read_line(), running.read_line(), running.read_line()), (#Some("git"), #Some(""), #None()))
		})
	})
}

programs_run_on_windows = () {
	on_windows(() <- (_ : commands.#Commands) {
		testing.equal(commands.output(commands.command("cmd", "/c", "echo", "hello")), "hello\r\n")
		testing.equal(commands.run(commands.command("cmd", "/c", "exit", "3")).status, 3)
		testing.equal(commands.status(commands.command("cmd", "/c", "exit", "0")), 0)
	})
}

a_batch_file_is_not_a_program = () {
	on_windows(() <- (files : #Files, _ : #Scope) {
		batch = files.temporary_directory() <> "/x.bat"
		files.write(batch, "@echo %1\r\n")
		message = "A batch file is run by 'cmd /c', which reads its arguments as commands."
		testing.equal(
			testing.raises(() { commands.run(commands.command(batch, "a & echo b")) }),
			commands.#NotStarted(program = batch, message = message),
		)
	})
}

a_program_is_cancelled_on_windows = () {
	on_windows(() <- (clock : #Clock, _ : #Scope) {
		started = clock.ticks()
		// It would go on for half a minute.
		ran = tasks.start(() { commands.run(commands.command("ping", "-n", "30", "127.0.0.1")) })
		clock.sleep(500)
		ran.cancel()
		took = clock.ticks() - started
		testing.check(took < 20000, "It took " <> show(took) <> " ms to end after it was cancelled.")
	})
}
