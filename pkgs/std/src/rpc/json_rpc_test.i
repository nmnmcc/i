// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/queues,
	(ensure) = std/concurrency/scopes,
	std/concurrency/tasks,
	(show) = std/core,
	std/data/json,
	std/data/schemas,
	std/data/strings,
	(raise) = std/failures,
	std/http,
	std/http/server,
	(#None, #Some) = std/options,
	std/rpc,
	std/rpc/json_rpc,
	std/rpc/json_rpc/peers,
	std/rpc/protocols,
	(#Console) = std/system/console,
	std/testing,
)

(
	http_carries_every_call,
	http_and_web_sockets_carry_who_calls,
	a_channel_carries_every_call,
	a_web_socket_carries_every_call,
	a_web_socket_over_a_network_carries_every_call,
	messages_are_those_of_the_specification,
	parameters_have_names_or_positions,
	an_answer_has_the_codes_of_the_protocol,
	a_reserved_method_name_stops_the_program,
	an_error_of_another_server_is_understood,
	both_sides_can_call,
	what_has_arrived_is_answered_before_the_end,
	what_a_handler_prints_is_no_message,
	a_call_is_cancelled_by_its_id,
	an_id_belongs_to_one_call_at_a_time,
	subscriptions_have_a_limit,
	a_closed_channel_ends_the_calls,
	a_request_has_to_be_json,
	a_document_describes_the_methods,
)

address = "http://library/rpc"

// joined runs 'body' with one end of a channel, on whose other end these handlers answer.
joined = [A, N, M](handlers : Array[rpc.#Handler[(..N)]], body : (json_rpc.#Channel) <- (..M) -> A) -> A {
	(near, far, close) = peers.pair()
	(_, result) = tasks.both(() { json_rpc.serve(handlers, far) }, () { ensure(() { body(near) }, close) })
	result
}

http_carries_every_call = () {
	protocols.verify((handlers, body) { http.fixed(json_rpc.handler(handlers), () { body(json_rpc.client(address)) }) })
}

http_and_web_sockets_carry_who_calls = () {
	protocols.verify_callers((handlers, token, body) {
		http.fixed(json_rpc.handler(handlers), () <- (client : http.#Http) {
			body(json_rpc.client(address)) <- (http.authorized(client, token))
		})
	})
	protocols.verify_callers((handlers, token, body) {
		http.fixed(json_rpc.websocket(handlers), () <- (client : http.#Http) {
			over_web_socket(address, body) <- (http.authorized(client, token))
		})
	})
}

a_channel_carries_every_call = () {
	protocols.verify((handlers, body) {
		joined(handlers, (channel) { json_rpc.connect(channel, () <- (remote : rpc.#Remote) { body(remote) }) })
	})
}

over_web_socket = (url : String, body : (rpc.#Remote) -> ()) {
	http.connect(url, (socket) {
		json_rpc.connect(json_rpc.over(socket), () <- (remote : rpc.#Remote) { body(remote) })
	})
}

a_web_socket_carries_every_call = () {
	protocols.verify((handlers, body) {
		http.fixed(json_rpc.websocket(handlers), () { over_web_socket(address, body) })
	})
}

a_web_socket_over_a_network_carries_every_call = () {
	protocols.verify((handlers, body) {
		testing.real(() {
			server.serve(json_rpc.websocket(handlers), (url) { http.live(() { over_web_socket(url, body) }) })
		})
	})
}

numbers = rpc.query("subtract", @schemas.of((minuend = schemas.int, subtrahend = schemas.int)), schemas.int)
sum = rpc.query("sum", schemas.array(schemas.int), schemas.int)
update = rpc.mutation("update", schemas.array(schemas.int), schemas.nothing)
get_data = rpc.query("get_data", schemas.nothing, @schemas.of((schemas.string, schemas.int)))

arithmetic = arrays.of(
	rpc.handle(numbers, (input) { input.minuend - input.subtrahend }),
	rpc.handle(sum, (input) { arrays.sum(input) }),
	rpc.handle(update, (_) { () }),
	rpc.handle(get_data, (_) { ("hello", 5) }),
)

messages_are_those_of_the_specification = () {
	// The examples of the specification, https://www.jsonrpc.org/specification#examples.
	http.fixed(json_rpc.handler(arithmetic), () {
		sent = (text : String) -> String {
			http.body_text(http.post(address, text, arrays.of(("Content-Type", "application/json"))))
		}
		same = (text : String, answer : String) {
			testing.equal(json.parse(sent(text)), json.parse(answer))
		}
		same("{\"jsonrpc\": \"2.0\", \"method\": \"subtract\", \"params\": [42, 23], \"id\": 1}", "{\"jsonrpc\": \"2.0\", \"result\": 19, \"id\": 1}")
		same("{\"jsonrpc\": \"2.0\", \"method\": \"subtract\", \"params\": [23, 42], \"id\": 2}", "{\"jsonrpc\": \"2.0\", \"result\": -19, \"id\": 2}")
		same(
			"{\"jsonrpc\": \"2.0\", \"method\": \"subtract\", \"params\": {\"subtrahend\": 23, \"minuend\": 42}, \"id\": 3}",
			"{\"jsonrpc\": \"2.0\", \"result\": 19, \"id\": 3}",
		)
		testing.equal(sent("{\"jsonrpc\": \"2.0\", \"method\": \"update\", \"params\": [1,2,3,4,5]}"), "")
		testing.equal(sent("{\"jsonrpc\": \"2.0\", \"method\": \"foobar\"}"), "")
		same(
			"{\"jsonrpc\": \"2.0\", \"method\": \"foobar\", \"id\": \"1\"}",
			"{\"jsonrpc\": \"2.0\", \"error\": {\"code\": -32601, \"message\": \"Method not found\"}, \"id\": \"1\"}",
		)
		unreadable = "{\"jsonrpc\": \"2.0\", \"error\": {\"code\": -32700, \"message\": \"Parse error\"}, \"id\": null}"
		same("{\"jsonrpc\": \"2.0\", \"method\": \"foobar, \"params\": \"bar\", \"baz]", unreadable)
		wrong = "{\"jsonrpc\": \"2.0\", \"error\": {\"code\": -32600, \"message\": \"Invalid Request\"}, \"id\": null}"
		same("{\"jsonrpc\": \"2.0\", \"method\": 1, \"params\": \"bar\"}", wrong)
		same("[{\"jsonrpc\": \"2.0\", \"method\": \"sum\", \"params\": [1,2,4], \"id\": \"1\"},{\"jsonrpc\": \"2.0\", \"method\"]", unreadable)
		same("[]", wrong)
		same("[1]", "[" <> wrong <> "]")
		same("[1,2,3]", "[" <> wrong <> "," <> wrong <> "," <> wrong <> "]")
		same(
			"[{\"jsonrpc\": \"2.0\", \"method\": \"sum\", \"params\": [1,2,4], \"id\": \"1\"},"
				<> "{\"jsonrpc\": \"2.0\", \"method\": \"update\", \"params\": [7]},"
				<> "{\"jsonrpc\": \"2.0\", \"method\": \"subtract\", \"params\": [42,23], \"id\": \"2\"},"
				<> "{\"foo\": \"boo\"},"
				<> "{\"jsonrpc\": \"2.0\", \"method\": \"foo.get\", \"params\": {\"name\": \"myself\"}, \"id\": \"5\"},"
				<> "{\"jsonrpc\": \"2.0\", \"method\": \"get_data\", \"id\": \"9\"}]",
			"[{\"jsonrpc\": \"2.0\", \"result\": 7, \"id\": \"1\"},"
				<> "{\"jsonrpc\": \"2.0\", \"result\": 19, \"id\": \"2\"},"
				<> wrong
				<> ",{\"jsonrpc\": \"2.0\", \"error\": {\"code\": -32601, \"message\": \"Method not found\"}, \"id\": \"5\"},"
				<> "{\"jsonrpc\": \"2.0\", \"result\": [\"hello\", 5], \"id\": \"9\"}]",
		)
		testing.equal(sent("[{\"jsonrpc\": \"2.0\", \"method\": \"update\", \"params\": [1]},{\"jsonrpc\": \"2.0\", \"method\": \"sum\"}]"), "")
	})
}

// answered returns what the server answers to a call with these members, without the members that every answer has.
answered = [N](handlers : Array[rpc.#Handler[()]], members : String) {
	http.fixed(json_rpc.handler(handlers), () {
		text = "{\"jsonrpc\": \"2.0\", \"id\": 1, " <> members <> "}"
		http.body_text(http.post(address, text, arrays.of(("Content-Type", "application/json"))))
		|> strings.replace("\"id\":1,\"jsonrpc\":\"2.0\",", "")
		|> strings.replace(",\"id\":1,\"jsonrpc\":\"2.0\"", "")
	})
}

parameters_have_names_or_positions = () {
	twice = rpc.query("twice", schemas.int, schemas.int)
	next = rpc.query("next", schemas.optional(schemas.int), schemas.optional(schemas.int))
	handlers = arrays.of(
		rpc.handle(twice, (number) { number * 2 }),
		rpc.handle(next, (#Some(number)) { #Some(number + 1) } & (#None()) { #None() }),
		rpc.handle(numbers, (input) { input.minuend - input.subtrahend }),
	)
	testing.equal(answered(handlers, "\"method\": \"twice\", \"params\": [4]"), "{\"result\":8}")
	testing.equal(answered(handlers, "\"method\": \"next\", \"params\": [4]"), "{\"result\":5}")
	testing.equal(answered(handlers, "\"method\": \"next\", \"params\": [null]"), "{\"result\":null}")
	testing.equal(answered(handlers, "\"method\": \"next\""), "{\"result\":null}")
	issue = (path : String, message : String) {
		"{\"error\":{\"code\":-32602,\"data\":{\"issues\":[{\"message\":\"" <> message <> "\",\"path\":\"" <> path <> "\"}]},\"message\":\"Invalid params\"}}"
	}
	testing.equal(answered(handlers, "\"method\": \"twice\", \"params\": [4, 5]"), issue("$", "Expected an integer, but found an array."))
	testing.equal(answered(handlers, "\"method\": \"subtract\", \"params\": [1, 2, 3]"), issue("$", "Expected at most 2 parameters."))
	testing.equal(answered(handlers, "\"method\": \"subtract\", \"params\": [1]"), issue("$.subtrahend", "This member is required."))
}

#Gone = (id = Int)

an_answer_has_the_codes_of_the_protocol = () {
	find = rpc.query("find", schemas.int, schemas.string, rpc.errors(@schemas.of(#Gone(id = schemas.int)), status = 410))
	count = rpc.subscription("count", schemas.int, schemas.int)
	handlers = arrays.of(
		rpc.handle(find, (id) { raise(#Gone(id = id)) }),
		rpc.publish(count, (until, send) { arrays.each(arrays.range(0, until), send) }),
	)
	testing.equal(answered(handlers, "\"method\": \"find\", \"params\": [4]"), "{\"error\":{\"code\":410,\"data\":{\"$type\":\"Gone\",\"id\":4},\"message\":\"#Gone(id = 4)\"}}")
	item = (number : String) { "data: {\"jsonrpc\":\"2.0\",\"method\":\"rpc.item\",\"params\":{\"id\":1,\"item\":" <> number <> "}}\n\n" }
	testing.equal(answered(handlers, "\"method\": \"count\", \"params\": [2]"), item("0") <> item("1") <> "data: {\"result\":null}\n\n")
}

a_reserved_method_name_stops_the_program = () {
	reserved = arrays.of(rpc.handle(rpc.query("rpc.find", schemas.nothing, schemas.int), (_) { 1 }))
	message = "'rpc.find' cannot be the name of a procedure, because JSON-RPC keeps the names that begin with 'rpc.'."
	(near, _, close) = peers.pair()
	testing.equal(testing.panics(() { json_rpc.handler(reserved) }), "json_rpc.handler: " <> message)
	testing.equal(testing.panics(() { json_rpc.websocket(reserved) }), "json_rpc.websocket: " <> message)
	testing.equal(testing.panics(() { json_rpc.serve(reserved, near) }), "json_rpc.serve: " <> message)
	testing.equal(testing.panics(() { json_rpc.stdio(reserved) }), "json_rpc.stdio: " <> message)
	testing.equal(testing.panics(() { json_rpc.connect(near, () { () }, reserved) }), "json_rpc.connect: " <> message)
	close()
}

an_error_of_another_server_is_understood = () {
	raised = (answer : String, status : Int = 200) {
		http.fixed((_) { http.with_header(http.text(answer, status = status), "Content-Type", "application/json") }, () {
			testing.raises(() { rpc.call(sum, arrays.of(1)) <- (json_rpc.client(address)) })
		})
	}
	error = (members : String) { raised("{\"jsonrpc\": \"2.0\", \"id\": 1, \"error\": {" <> members <> "}}") }
	issue = schemas.#Issue(path = "$", message = "No.")
	testing.equal(error("\"code\": -32602, \"message\": \"No.\", \"data\": 7"), schemas.#Invalid(issues = arrays.of(issue)))
	testing.equal(error("\"code\": -32601, \"message\": \"No.\""), rpc.#Unexpected(status = 404, message = "No."))
	testing.equal(error("\"code\": -32603, \"message\": \"No.\""), rpc.#Unexpected(status = 500, message = "No."))
	testing.equal(error("\"code\": -32700, \"message\": \"No.\""), rpc.#Unexpected(status = 400, message = "No."))
	testing.equal(error("\"code\": -32000, \"message\": \"Busy.\""), rpc.#Unexpected(status = -32000, message = "Busy."))
	testing.equal(raised("{}"), rpc.#Unexpected(status = 200, message = "{}"))
	testing.equal(raised("Bad gateway", status = 502), rpc.#Unexpected(status = 502, message = "Bad gateway"))
}

both_sides_can_call = () {
	name = rpc.query("name", schemas.nothing, schemas.string)
	(near, far, close) = peers.pair()
	named = (own : String) { arrays.of(rpc.handle(name, (_) { own })) }
	// A side that leaves answers no more, so each stays until the other has its answer.
	(near_is_done, far_is_done) = (queues.unbounded[()](), queues.unbounded[()]())
	asked = (mine : queues.#Queue[()], theirs : queues.#Queue[()]) {
		answer = rpc.call(name, ())
		mine.offer(())
		_ = theirs.take()
		answer
	}
	(first, second) = tasks.both(
		() { json_rpc.connect(near, () { asked(near_is_done, far_is_done) }, named("near")) },
		() { json_rpc.connect(far, () { asked(far_is_done, near_is_done) }, named("far")) },
	)
	close()
	testing.equal((first, second), ("far", "near"))
}

// spoken returns what the handlers write to standard output and to standard error for these lines of standard input.
spoken = (handlers : Array[rpc.#Handler[(#Console)]], ..texts : String) {
	input = queues.unbounded[String]()
	output = queues.unbounded[String]()
	errors = queues.unbounded[String]()
	arrays.each(arrays.of(..texts), input.offer)
	input.close()
	json_rpc.stdio(handlers) <- (#Console(write = output.offer, write_error = errors.offer, read_line = input.take, read_all = () { "" }))
	output.close()
	errors.close()
	(queues.drain(output), queues.drain(errors))
}

call = (id : Int, method : String, params : String) -> String {
	"{\"jsonrpc\":\"2.0\",\"id\":" <> show(id) <> ",\"method\":\"" <> method <> "\",\"params\":" <> params <> "}"
}

result = (id : Int, value : String) -> String { "{\"id\":" <> show(id) <> ",\"jsonrpc\":\"2.0\",\"result\":" <> value <> "}\n" }

what_has_arrived_is_answered_before_the_end = () {
	(output, _) = spoken(arithmetic, call(1, "sum", "[1,2]"), call(2, "sum", "[3,4]"), call(3, "update", "[]"))
	testing.equal(arrays.sort(output), arrays.of(result(1, "3"), result(2, "7"), result(3, "null")))
}

what_a_handler_prints_is_no_message = () {
	say = rpc.query("say", schemas.string, schemas.string)
	handler = rpc.handle(say, (word) <- (console : #Console) {
		console.write(word)
		word
	})
	testing.equal(spoken(arrays.of(handler), call(1, "say", "[\"hi\"]")), (arrays.of(result(1, "\"hi\"")), arrays.of("hi")))
}

a_call_is_cancelled_by_its_id = () {
	begun = queues.unbounded[String]()
	ended = queues.unbounded[String]()
	wait = rpc.query("wait", schemas.string, schemas.nothing)
	handler = rpc.handle(wait, (name) {
		ensure(() {
			begun.offer(name)
			_ = queues.unbounded[Int]().take()
			()
		}, () { ended.offer(name) })
	})
	joined(arrays.of(handler), (channel) {
		channel.send(call(7, "wait", "[\"first\"]"))
		channel.send(call(8, "wait", "[\"second\"]"))
		_ = begun.take()
		_ = begun.take()
		channel.send("{\"jsonrpc\":\"2.0\",\"method\":\"rpc.cancel\",\"params\":{\"id\":8}}")
		testing.equal(ended.take(), #Some("second"))
		channel.send("{\"jsonrpc\":\"2.0\",\"method\":\"rpc.cancel\",\"params\":{\"id\":7}}")
		testing.equal(ended.take(), #Some("first"))
		// A call that was cancelled is not answered.
		channel.send(call(9, "gone", "[]"))
		testing.contains(options.or_panic(channel.receive()), "\"id\":9")
	})
}

an_id_belongs_to_one_call_at_a_time = () {
	go = queues.unbounded[Int]()
	wait = rpc.query("wait", schemas.nothing, schemas.optional(schemas.int))
	joined(arrays.of(rpc.handle(wait, (_) { go.take() })), (channel) {
		channel.send(call(1, "wait", "[]"))
		channel.send(call(1, "wait", "[]"))
		testing.equal(channel.receive(), #Some("{\"error\":{\"code\":-32600,\"message\":\"Invalid Request\"},\"id\":null,\"jsonrpc\":\"2.0\"}"))
		go.offer(5)
		testing.equal(channel.receive(), #Some(strings.trim(result(1, "5"))))
		channel.send(call(1, "wait", "[]"))
		go.offer(6)
		testing.equal(channel.receive(), #Some(strings.trim(result(1, "6"))))
	})
}

subscriptions_have_a_limit = () {
	ticks = rpc.subscription("ticks", schemas.nothing, schemas.int)
	(near, far, close) = peers.pair()
	started = queues.unbounded[()]()
	handler = rpc.publish(ticks, (_, publish) {
		publish(1)
		_ = queues.unbounded[()]().take()
		()
	})
	_ = tasks.both(
		() { json_rpc.serve(arrays.of(handler), far, concurrency = 1) },
		() {
			json_rpc.connect(near, () {
				scopes.run(() {
					first = tasks.start(() { testing.raises(() { rpc.subscribe(ticks, (), (_) { started.offer(()) }) }) })
					_ = started.take()
					testing.equal(
						testing.raises(() { rpc.subscribe(ticks, (), (_) { () }) }),
						rpc.#Unexpected(status = 503, message = "Too many calls run at the same time."),
					)
					first.cancel()
				})
			})
			close()
		},
	)
	()
}

a_closed_channel_ends_the_calls = () {
	(near, _, close) = peers.pair()
	lost = rpc.#Unreachable(message = "The connection was closed before the end of 'sum'.")
	json_rpc.connect(near, () {
		(raised, _) = tasks.both(
			() { testing.raises(() { rpc.call(sum, arrays.of(1)) }) },
			close,
		)
		testing.equal(raised, lost)
		testing.equal(testing.raises(() { rpc.call(sum, arrays.of(1)) }), lost)
	})
}

a_request_has_to_be_json = () {
	http.fixed(json_rpc.handler(arithmetic), () {
		testing.equal(http.post(address, call(1, "sum", "[1]")).status, 415)
		response = http.get(address)
		testing.equal((response.status, http.header(response, "Allow")), (405, #Some("POST")))
	})
}

a_document_describes_the_methods = () {
	#Point = (x = Float, y = Float)
	#Outside = ()
	point = @schemas.of(#Point(x = schemas.float, y = schemas.float))
	outside = rpc.errors(@schemas.of(#Outside()), status = 422)
	handlers = arrays.of(
		rpc.handle(numbers, (input) { input.minuend }),
		rpc.handle(rpc.mutation("move", @schemas.of((point = point, by = schemas.optional(schemas.float))), point, outside, "Moves a point"), (input) { input.point }),
		rpc.publish(rpc.subscription("points", schemas.int, point), (_, _) { () }),
		rpc.handle(sum, (_) { 0 }),
		rpc.handle(rpc.query("clamp", @schemas.of((low = schemas.optional(schemas.int), value = schemas.int)), schemas.int), (input) { input.value }),
		rpc.handle(rpc.query("larger", @schemas.of((schemas.int, schemas.int)), schemas.int), (input) { input.0 }),
		rpc.handle(rpc.mutation("rename", schemas.dictionary(schemas.string), schemas.nothing), (_) { () }),
	)
	document = json_rpc.openrpc("Points", "1.0", handlers)
	testing.snapshot(json.stringify(document, indent = "\t") <> "\n", "openrpc.json")
	discover = rpc.query("rpc.discover", schemas.nothing, schemas.anything)
	testing.equal(rpc.call(discover, ()) <- (rpc.local(json_rpc.described("Points", "1.0", handlers))), document)
}
