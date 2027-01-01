// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The boundary at which an HTTP client or server enters a trace.

(
	std/concurrency/locals,
	(Option) = std/options,
)

(
	Trace,
	listen,
	request,
)

// A Trace receives the method and the incoming traceparent, absent for a client. Its argument to the body is
// the traceparent to send, empty when tracing is off.
Trace = [A, N](String, Option[String], (String) <- (..N) -> A) <- (..N) -> A

quiet : Trace = [A, N](_ : String, _ : Option[String], body : (String) <- (..N) -> A) -> A { body("") }

current = locals.new[Trace](quiet)

// listen installs 'trace' for the requests of a call and the tasks it starts.
listen = [A, N](trace : Trace, body : () <- (..N) -> A) -> A { current.run(trace, body) }

// request calls 'body' with the outgoing header in a span of this request.
request = [A, N](method : String, parent : Option[String], body : (String) <- (..N) -> A) -> A {
	current.get()(method, parent, body)
}
