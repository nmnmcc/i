// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/data/schemas,
	(raise) = std/failures,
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
	an_error_of_a_procedure_without_errors_stops_the_program,
)

handlers_answer_in_the_same_program = () {
	protocols.verify((handlers, body) { body(rpc.local(handlers)) })
}

who_calls_is_what_the_program_says = () {
	// Where no request has headers, the program provides them.
	protocols.verify_callers((handlers, token, body) {
		body(rpc.local(handlers)) <- (rpc.#Caller(headers = arrays.of(("authorization", "Bearer " <> token))))
	})
}

the_caller_is_read_from_the_headers = () {
	read = (headers : Array[(String, String)]) {
		(rpc.token(), rpc.header("x-trace")) <- (rpc.#Caller(headers = headers))
	}
	testing.equal(read(arrays.of(("Authorization", "Bearer abc"), ("X-Trace", "7"))), (#Some("abc"), #Some("7")))
	testing.equal(read(arrays.of(("AUTHORIZATION", "bearer   abc "))), (#Some("abc"), #None()))
	testing.equal(read(arrays.of(("Authorization", "Basic abc"))), (#None(), #None()))
	testing.equal(read(arrays.of()), (#None(), #None()))
}

a_handler_authenticates_as_the_description_says = () {
	public = rpc.query("public", schemas.nothing, schemas.string)
	private = rpc.query("private", schemas.nothing, schemas.string, authenticated = #True())
	ticks = rpc.subscription("ticks", schemas.nothing, schemas.int, authenticated = #True())
	news = rpc.subscription("news", schemas.nothing, schemas.int)
	authenticate = () { "Ada" }
	testing.equal(
		testing.panics(() { rpc.handle(private, (_) { "" }) }),
		"rpc.handle: 'private' is authenticated, so it is answered with 'handle_authenticated'.",
	)
	testing.equal(
		testing.panics(() { rpc.handle_authenticated(public, authenticate, (_, _) { "" }) }),
		"rpc.handle_authenticated: 'public' is not authenticated, so say 'authenticated = #True()' in its description.",
	)
	testing.equal(
		testing.panics(() { rpc.publish(ticks, (_, _) { () }) }),
		"rpc.publish: 'ticks' is authenticated, so it is answered with 'publish_authenticated'.",
	)
	testing.equal(
		testing.panics(() { rpc.publish_authenticated(news, authenticate, (_, _, _) { () }) }),
		"rpc.publish_authenticated: 'news' is not authenticated, so say 'authenticated = #True()' in its description.",
	)
}

#Boom = ()

an_error_of_a_procedure_without_errors_stops_the_program = () {
	explode = rpc.query("explode", schemas.nothing, schemas.nothing, rpc.no_errors[#Boom]())
	handler = rpc.handle(explode, (_) { raise(#Boom()) })
	testing.equal(
		testing.panics(() { rpc.call(explode, ()) <- (rpc.local(arrays.of(handler))) }),
		"rpc.handle: 'explode' has no errors, but its handler raised #Boom().",
	)
}
