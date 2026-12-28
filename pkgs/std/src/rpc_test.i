// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/data/schemas,
	(#None, #Some) = std/options,
	std/rpc,
	std/rpc/protocols,
	std/testing,
)

(
	handlers_answer_in_the_same_program,
	who_calls_is_what_the_program_says,
	the_caller_is_read_from_the_headers,
	a_handler_authenticates_as_the_description_says,
)

handlers_answer_in_the_same_program = () {
	protocols.verify((handlers, body) { body(rpc.local(handlers)) })
}

// Where no request has headers, the program provides them.
who_calls_is_what_the_program_says = () {
	protocols.verify_callers((handlers, token, body) {
		body(rpc.local(handlers)) <- (rpc.#Caller(headers = arrays.of(("authorization", "Bearer " <> token))))
	})
}

the_caller_is_read_from_the_headers = () {
	given = (headers : Array[(String, String)]) {
		(rpc.token(), rpc.header("x-trace")) <- (rpc.#Caller(headers = headers))
	}
	testing.equal(given(arrays.of(("Authorization", "Bearer abc"), ("X-Trace", "7"))), (#Some("abc"), #Some("7")))
	testing.equal(given(arrays.of(("AUTHORIZATION", "bearer   abc "))), (#Some("abc"), #None()))
	testing.equal(given(arrays.of(("Authorization", "Basic abc"))), (#None(), #None()))
	testing.equal(given(arrays.of()), (#None(), #None()))
}

a_handler_authenticates_as_the_description_says = () {
	public = rpc.query("public", schemas.nothing, schemas.string)
	private = rpc.query("private", schemas.nothing, schemas.string, authenticated = #True())
	authenticate = () { "Ada" }
	testing.equal(
		testing.panics(() { rpc.handle(private, (_) { "" }) }),
		"rpc: 'private' is authenticated, so it is answered with 'handle_authenticated' or 'publish_authenticated'.",
	)
	testing.equal(
		testing.panics(() { rpc.handle_authenticated(public, authenticate, (_, _) { "" }) }),
		"rpc: 'public' is not authenticated, so say 'authenticated = #True()' in its description.",
	)
}
