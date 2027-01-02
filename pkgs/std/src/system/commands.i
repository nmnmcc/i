// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Other programs of the computer, which '#Commands' runs. A program receives its arguments as they are, without a
// shell.
//
//     version = commands.output(commands.command("git", "--version"))
//
// 'output' returns what a program writes, and fails when it ends with a status other than 0; 'run' returns its status
// and what it wrote; 'status' runs it with the console of this program; and 'start' lets this program talk to it while
// it runs. A name without '/' is looked for in the directories of the variable 'PATH', never in the current directory,
// and a path with '/' starts at the directory of the command.
//
// When a task that waits for a program is cancelled, or the scope of 'start' ends, the program is asked to end, and
// ended after five seconds if it has not. On systems other than Windows, a program that 'run' or 'start' runs has a
// group of its own, which is ended with it, so the programs that it has started end too. It has no terminal there to
// ask for a password; 'status' gives it the console. 'main' receives 'live'. A test provides 'fixed', which runs none.

(
	std/collections/arrays,
	std/concurrency/queues,
	(#Scope) = std/concurrency/scopes,
	(if) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, Option) = std/options,
	(Result) = std/results,
)

(
	#Commands(..),
	#Command(..),
	#Finished(..),
	#Running(..),
	#NotStarted(..),
	#Exited(..),
	#Closed(..),
	CommandError,
	command,
	run,
	output,
	status,
	start,
	live,
	fixed,
)

// A #Command is a program to run, with its arguments, its directory, and variables of its environment.
#Command = (
	program   = String,
	arguments = Array[String],
	// The directory in which it runs. Without one, it runs in that of this program.
	directory = Option[String],
	// Variables of the environment that it has besides those of this program, or instead of them, as pairs of a name
	// and a value.
	variables = Array[(String, String)],
)

// A #Finished is a program that has ended: its status, and what it wrote to standard output and to standard error, as
// UTF-8.
#Finished = (status = Int, output = String, errors = String)

// A #Running is a program that runs, which this one talks to.
#Running = (
	// Writes to its standard input. It fails once the program reads no more.
	write = (String | Bytes) <- (#Fail[#Closed]) -> (),
	// Ends its standard input.
	close = () -> (),
	// The next part of its standard output, or '#None' at the end.
	read = () -> Option[Bytes],
	// The next line of its standard output, without its line break, or '#None' at the end.
	read_line = () -> Option[String],
	// What it has written to standard error, its last 64 KiB.
	errors = () -> String,
	// Waits until it has ended, and returns its status.
	wait = () -> Int,
	// Ends it at once, with the programs that it has started.
	kill = () -> (),
)

// #NotStarted says that a program could not be started: there is none of the name, or it may not be run.
#NotStarted = (program = String, message = String)

// #Exited says that a program has ended with a status other than 0.
#Exited = (command = #Command, status = Int, errors = String)

// #Closed says that a program reads no more input.
#Closed = ()

// CommandError is what running a program can raise.
CommandError = #NotStarted | #Exited | #Closed

// A #Commands runs other programs of the computer.
#Commands = (
	// Runs a program to its end with the text as its standard input.
	run = (#Command, String) <- (#Fail[#NotStarted]) -> #Finished,
	// Runs a program with the console of this program, and returns its status.
	status = (#Command) <- (#Fail[#NotStarted]) -> Int,
	// Starts a program that this one talks to, which is ended when the scope ends.
	start = (#Command) <- (#Scope, #Fail[#NotStarted]) -> #Running,
)

// command returns the command of a program with its arguments. Change what differs by spreading it:
//
//     log = commands.command("git", "log", "--oneline")
//     commands.output(commands.#Command(..log, directory = #Some("repository")))
command = (program : String, ..arguments : String) -> #Command {
	#Command(program = program, arguments = arrays.of(..arguments), directory = #None(), variables = arrays.of())
}

// run runs a program to its end with 'input' as its standard input, and returns its status and what it wrote.
run = (command : #Command, input : String = "") <- (runner : #Commands, _ : #Fail[#NotStarted]) -> #Finished {
	runner.run(command, input)
}

// output returns what a program writes to standard output. It raises '#Exited' when the program ends with a status
// other than 0.
output = (command : #Command, input : String = "") <- (runner : #Commands, _ : #Fail[#NotStarted | #Exited]) -> String {
	finished = runner.run(command, input)
	@if(
		finished.status == 0,
		finished.output,
		raise(#Exited(command = command, status = finished.status, errors = finished.errors)),
	)
}

// status runs a program with the console of this program, such as an editor, and returns its status.
status = (command : #Command) <- (runner : #Commands, _ : #Fail[#NotStarted]) -> Int { runner.status(command) }

// start starts a program that this one talks to. It is ended when the scope ends, if it has not ended.
start = (command : #Command) <- (runner : #Commands, _ : #Scope, _ : #Fail[#NotStarted]) -> #Running {
	runner.start(command)
}

spawn : (String, Array[String], String, Array[(String, String)], Bool) -> Any = @extern("i_p_spawn")
finish : (Any, Bytes) -> (Int, String, String) = @extern("i_p_finish_process")
close_input : (Any) -> () = @extern("i_p_close_input")
write_input : (Any, Bytes) -> Bool = @extern("i_p_write_input")
read_output : (Any) -> Array[Bytes] = @extern("i_p_read_output")
read_output_line : (Any) -> Array[String] = @extern("i_p_read_output_line")
error_output : (Any) -> String = @extern("i_p_error_output")
wait_for : (Any) -> Int = @extern("i_p_wait_process")
kill_program : (Any) -> () = @extern("i_p_kill_process")
end : (Any) -> () = @extern("i_p_end_process")

launch = (command : #Command, console : Bool) <- (_ : #Foreign, _ : #Fail[#NotStarted]) -> Any {
	directory = options.default_value(command.directory, "")
	spawn(command.program, command.arguments, directory, command.variables, console)
	|> (message : String) { raise(#NotStarted(program = command.program, message = message)) }
	 & (handle) { handle }
}

// Starts a program that is asked to end when the scope ends, also if its task is cancelled right after the start.
held = (command : #Command, console : Bool) <- (_ : #Foreign, _ : #Scope, _ : #Fail[#NotStarted]) -> Any {
	scopes.acquire(() { launch(command, console) }, (handle) { end(handle) })
}

// live returns the programs of the computer.
live = () <- (foreign : #Foreign) -> #Commands {
	#Commands(
		run = (command, input) {
			scopes.run(() {
				(status, output, errors) = finish(held(command, #False()), encoding.to_utf8(input))
				#Finished(status = status, output = output, errors = errors)
			}) <- (foreign)
		},
		status = (command) {
			scopes.run(() { wait_for(held(command, #True())) }) <- (foreign)
		},
		start = (command) <- (_ : #Scope) {
			running(held(command, #False())) <- (foreign)
		},
	)
}

// The program that 'handle' stands for.
running = (handle : Any) <- (foreign : #Foreign) -> #Running {
	#Running(
		write = (data : String | Bytes) {
			sent = data |> (text : String) { encoding.to_utf8(text) } & (encoded : Bytes) { encoded }
			accepted = write_input(handle, sent) <- (foreign)
			@if(accepted, (), raise(#Closed()))
		},
		close     = () { close_input(handle) <- (foreign) },
		read      = () { arrays.first(read_output(handle) <- (foreign)) },
		read_line = () { arrays.first(read_output_line(handle) <- (foreign)) },
		errors    = () { error_output(handle) <- (foreign) },
		wait      = () { wait_for(handle) <- (foreign) },
		kill      = () { kill_program(handle) <- (foreign) },
	)
}

// fixed runs 'body' with commands that run no program: each gives what 'respond' returns for it and its input, such as
// in a test. 'start' calls 'respond' with no input, and ignores what is written to the program.
fixed = [A, N, M](
	respond : (#Command, String) <- (..N, #Fail[#NotStarted]) -> #Finished,
	body    : () <- (..M, #Commands) -> A,
) -> A {
	// The commands come from 'body', and the services of 'respond' from here.
	answer = core.bound(((command : #Command, input : String)) -> Result[#Finished, #NotStarted] {
		catch(() { respond(command, input) })
	})
	finished = (command : #Command, input : String) { results.or_raise(answer((command, input))) }
	body() <- (#Commands(
		run    = finished,
		status = (command) { finished(command, "").status },
		start = (command) <- (_ : #Scope) {
			ended = finished(command, "")
			lines = queues.unbounded[String]()
			arrays.each(strings.lines(ended.output), lines.offer)
			lines.close()
			#Running(
				write     = (_) { () },
				close     = () { () },
				read      = () { lines.take() |> options.map((line) { encoding.to_utf8(line <> "\n") }) },
				read_line = lines.take,
				errors    = () { ended.errors },
				wait      = () { ended.status },
				kill      = () { () },
			)
		},
	))
}
