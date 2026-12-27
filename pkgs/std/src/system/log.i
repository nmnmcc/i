// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Logging: messages about what a program does, apart from its output. '#Log' is the service that takes them. A function
// that logs names it:
//
//     give_back = (book : Int) <- (log : #Log) { log.info("returned", book = book) }
//
// The labels are fields: what a message is about, apart from its text, so that it can be searched and counted.
//
// 'main' receives 'live', which writes to standard error. A library can add to the messages of its caller, and a test can
// keep them or discard them.

(
	std/collections/arrays,
	(#Cons, #Nil, List, to_array) = std/collections/lists,
	(cell) = std/concurrency/states,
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

// A message that 'capture' keeps: its level, its text, and its fields, such as '("info", "returned", book = 3)'.
Message = (String, String, .. = Any)

// The log that writes to standard error.
live = () <- (console : #Console, process : #Process) -> #Log {
	to(console.write_error, process.variable("I_LOG") == #Some("debug"))
}

// The log that writes each message as a line, such as 'info: returned book=3'. Without 'verbose', it leaves out the messages
// of the level 'debug'.
to = (write : (String) -> (), verbose : Bool = #True()) -> #Log {
	report = (level : String) { (message : String, .. = fields : Any) { write(line(level, message, fields)) } }
	#Log(
		debug = verbose |> (#True()) { report("debug") } & (#False()) { (_ : String, ..) { () } },
		info  = report("info"),
		warn  = report("warning"),
		error = report("error"),
	)
}

// Runs 'body' with a log that puts 'prefix' before every message and passes it to the log of the caller.
prefixed = [A, N](prefix : String, body : () <- (..N, #Log) -> A) <- (log : #Log) -> A {
	body() <- (#Log(
		debug = (message : String, .. = fields : Any) { log.debug(prefix <> message, ..fields) },
		info  = (message : String, .. = fields : Any) { log.info(prefix <> message, ..fields) },
		warn  = (message : String, .. = fields : Any) { log.warn(prefix <> message, ..fields) },
		error = (message : String, .. = fields : Any) { log.error(prefix <> message, ..fields) },
	))
}

// Runs 'body' with a log that adds 'known' to the fields of every message, as in 'log.annotated((request = 7), body)'. A
// field that a message has itself stays.
annotated = [A, N](known : (.. = Any), body : () <- (..N, #Log) -> A) <- (log : #Log) -> A {
	body() <- (#Log(
		debug = (message : String, .. = fields : Any) { log.debug(message, ..known, ..fields) },
		info  = (message : String, .. = fields : Any) { log.info(message, ..known, ..fields) },
		warn  = (message : String, .. = fields : Any) { log.warn(message, ..known, ..fields) },
		error = (message : String, .. = fields : Any) { log.error(message, ..known, ..fields) },
	))
}

// Runs 'body' with a log that discards every message.
silent = [A, N](body : () <- (..N, #Log) -> A) -> A {
	ignore = (_ : String, ..) { () }
	body() <- (#Log(debug = ignore, info = ignore, warn = ignore, error = ignore))
}

// Runs 'body' with a log that keeps every message.
capture = [A, N](body : () <- (..N, #Log) -> A) -> (value = A, messages = Array[Message]) {
	cell(#Nil(), (get : () -> List[Message], _ : (List[Message]) -> (), update : ((List[Message]) -> List[Message]) -> List[Message]) {
		keep = (level : String) {
			(message : String, .. = fields : Any) {
				_ = update((kept : List[Message]) -> List[Message] { #Cons((level, message, ..fields), kept) })
				()
			}
		}
		value = body() <- (#Log(debug = keep("debug"), info = keep("info"), warn = keep("warn"), error = keep("error")))
		(value = value, messages = arrays.reverse(to_array(get())))
	})
}
