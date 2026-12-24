// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Logging: messages about what a program does, apart from its output. A function that logs needs '#Log'. 'main'
// receives a log that writes to standard error; a library can add to the messages of its caller, and a test can keep
// them or discard them.

(
	std/arrays,
	(#Cons, #Nil, List, to_array) = std/lists,
	(cell) = std/states,
)

(
	#Log(..),
	debug,
	info,
	warn,
	error,
	prefixed,
	silent,
	capture,
)

#Log = (
	debug = (String) -> (),
	info  = (String) -> (),
	warn  = (String) -> (),
	error = (String) -> (),
)

// A message that helps to find a mistake. The log of 'main' writes it only when 'I_LOG' is 'debug'.
debug = (message : String) <- (log : #Log) -> () { log.debug(message) }

// A message about normal work.
info = (message : String) <- (log : #Log) -> () { log.info(message) }

// A message about something that may be a problem.
warn = (message : String) <- (log : #Log) -> () { log.warn(message) }

// A message about something that failed.
error = (message : String) <- (log : #Log) -> () { log.error(message) }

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
