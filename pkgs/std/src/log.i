// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Logging: messages about what a program does, apart from its output. '#Log' is the service that takes them. A function
// that logs names it:
//
//     give_back = (book : Int) <- (log : #Log) { log.info("returned " <> show(book)) }
//
// 'main' receives 'live', which writes to standard error. A library can add to the messages of its caller, and a test can
// keep them or discard them.

(
	std/arrays,
	(#Console) = std/console,
	(#Cons, #Nil, List, to_array) = std/lists,
	(#None, #Some) = std/options,
	(#Process) = std/process,
	(cell) = std/states,
)

(
	#Log(..),
	live,
	prefixed,
	silent,
	capture,
)

#Log = (
	// A message that helps to find a mistake. 'live' writes it only when the environment variable 'I_LOG' is 'debug'.
	debug = (String) -> (),
	// A message about normal work.
	info = (String) -> (),
	// A message about something that may be a problem.
	warn = (String) -> (),
	// A message about something that failed.
	error = (String) -> (),
)

// The log that writes to standard error.
live = () <- (console : #Console, process : #Process) -> #Log {
	report = (level : String) -> (String) -> () { (message : String) { console.write_error(level <> ": " <> message <> "\n") } }
	verbose = process.variable("I_LOG") |> (#Some(level)) { level == "debug" } & (#None()) { #False() }
	#Log(
		debug = verbose |> (#True()) { report("debug") } & (#False()) { (_ : String) { () } },
		info  = report("info"),
		warn  = report("warning"),
		error = report("error"),
	)
}

// Runs 'body' with a log that puts 'prefix' before every message and passes it to the log of the caller.
prefixed = [A, N](prefix : String, body : () <- (..N, #Log) -> A) <- (log : #Log) -> A {
	body() <- (#Log(
		debug = (message : String) { log.debug(prefix <> message) },
		info  = (message : String) { log.info(prefix <> message) },
		warn  = (message : String) { log.warn(prefix <> message) },
		error = (message : String) { log.error(prefix <> message) },
	))
}

// Runs 'body' with a log that discards every message.
silent = [A, N](body : () <- (..N, #Log) -> A) -> A {
	ignore = (_ : String) { () }
	body() <- (#Log(debug = ignore, info = ignore, warn = ignore, error = ignore))
}

// Runs 'body' with a log that keeps every message, as a pair of its level and its text.
capture = [A, N](body : () <- (..N, #Log) -> A) -> (value = A, messages = Array[(String, String)]) {
	cell(#Nil(), (get : () -> List[(String, String)], _ : (List[(String, String)]) -> (), update : ((List[(String, String)]) -> List[(String, String)]) -> List[(String, String)]) {
		keep = (level : String) -> (String) -> () {
			(message : String) {
				_ = update((kept : List[(String, String)]) -> List[(String, String)] { #Cons((level, message), kept) })
				()
			}
		}
		value = body() <- (#Log(debug = keep("debug"), info = keep("info"), warn = keep("warn"), error = keep("error")))
		(value = value, messages = arrays.reverse(to_array(get())))
	})
}
