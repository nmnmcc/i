// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Logging: messages about what a program does, apart from its output. '#Log' is the service that takes them. A function
// that logs names it:
//
//     give_back = (book : Int) <- (log : #Log) { log.info("returned", book = book) }
//
// The labels are fields: what a message is about, apart from its text, so that it can be searched and counted.
//
// 'main' receives 'live', which writes to standard error. A library can add to the messages of its caller, and a test
// can keep them or discard them.

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	std/concurrency/states,
	(if) = std/core,
	(csharp) = std/languages,
	(#Some) = std/options,
	(#Console) = std/system/console,
	(#Process) = std/system/process,
)

(
	#Log(..),
	Message,
	live,
	to,
	prefixed,
	annotated,
	silent,
	capture,
)

--- csharp pure
using System.Text;
using I.Runtime;

// The line of a message, with its fields as 'name=value'.
public static string Line(string level, string message, object fields)
{
    var set = (SetValue)fields;
    var line = new StringBuilder(level).Append(": ").Append(message);
    for (var i = 0; i < set.Shape.Labels.Length; i++)
        line.Append(' ').Append(set.Shape.Labels[i]).Append('=').Append(Runtime.Show(set.Fields[set.Shape.Positions + i]));
    return line.Append('\n').ToString();
}
--- i
// A #Log takes messages about what a program does.
#Log = (
	// A message that helps to find a mistake. 'live' writes it only when the environment variable 'I_LOG' is 'debug'.
	debug = (String, .. = Any) -> (),
	// A message about normal work.
	info = (String, .. = Any) -> (),
	// A message about something that may be a problem.
	warn = (String, .. = Any) -> (),
	// A message about something that failed.
	error = (String, .. = Any) -> (),
)

// A Message is what 'capture' keeps of a message: its level, its text, and its fields, such as
// '("info", "returned", book = 3)'.
Message = (String, String, .. = Any)

// live returns the log that writes to standard error. It writes the messages of the level 'debug' only when the
// environment variable 'I_LOG' is 'debug'.
live = () <- (console : #Console, process : #Process) -> #Log {
	to(console.write_error, verbose = process.variable("I_LOG") == #Some("debug"))
}

// to returns the log that passes each message to 'write' as a line, such as 'info: returned book=3'. Without 'verbose',
// it leaves out the messages of the level 'debug'.
to = (write : (String) -> (), verbose : Bool = #True()) -> #Log {
	report = (level : "debug" | "info" | "warning" | "error") {
		(message : String, .. = fields : Any) { write(line(level, message, fields)) }
	}
	#Log(
		debug = @if(verbose, report("debug"), discard),
		info  = report("info"),
		warn  = report("warning"),
		error = report("error"),
	)
}

// prefixed runs 'body' with a log that puts 'prefix' before the text of every message and passes it to the log of the
// caller.
prefixed = [A, N](prefix : String, body : () <- (..N, #Log) -> A) <- (log : #Log) -> A {
	body() <- (#Log(
		debug = (message, .. = fields) { log.debug(prefix <> message, ..fields) },
		info  = (message, .. = fields) { log.info(prefix <> message, ..fields) },
		warn  = (message, .. = fields) { log.warn(prefix <> message, ..fields) },
		error = (message, .. = fields) { log.error(prefix <> message, ..fields) },
	))
}

// annotated runs 'body' with a log that adds 'known' to the fields of every message, as in
// 'log.annotated((request = 7), body)'. A field that a message has itself stays.
annotated = [A, N](known : (.. = Any), body : () <- (..N, #Log) -> A) <- (log : #Log) -> A {
	body() <- (#Log(
		debug = (message, .. = fields) { log.debug(message, ..known, ..fields) },
		info  = (message, .. = fields) { log.info(message, ..known, ..fields) },
		warn  = (message, .. = fields) { log.warn(message, ..known, ..fields) },
		error = (message, .. = fields) { log.error(message, ..known, ..fields) },
	))
}

// silent runs 'body' with a log that discards every message.
silent = [A, N](body : () <- (..N, #Log) -> A) -> A {
	body() <- (#Log(debug = discard, info = discard, warn = discard, error = discard))
}

// capture runs 'body' with a log that keeps every message, also those of the level 'debug', and returns them, in the
// order in which they are logged, with the result of 'body'.
capture = [A, N](body : () <- (..N, #Log) -> A) -> (value = A, messages = Array[Message]) {
	nothing : List[Message] = #Nil()
	states.cell(nothing, (get, _, update) {
		keep = (level : "debug" | "info" | "warn" | "error") {
			(message : String, .. = fields : Any) {
				_ = update((kept) { #Cons((level, message, ..fields), kept) })
				()
			}
		}
		value = body() <- (#Log(debug = keep("debug"), info = keep("info"), warn = keep("warn"), error = keep("error")))
		(value = value, messages = arrays.reverse(lists.to_array(get())))
	})
}

// The operation of a log that discards a message.
discard = (_ : String, ..) { () }
