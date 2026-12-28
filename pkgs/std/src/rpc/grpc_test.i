// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/queues,
	(if, show) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/protobuf,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(or_panic, raise) = std/failures,
	std/http,
	std/http/server,
	(#None, #Some) = std/options,
	std/rpc,
	std/rpc/grpc,
	std/rpc/grpc/frames,
	std/rpc/grpc/statuses,
	std/rpc/protocols,
	std/system/time,
	std/testing,
)

(
	memory_carries_every_call,
	the_network_carries_every_call,
	a_compressed_network_carries_every_call,
	the_network_carries_who_calls,
	a_document_describes_the_methods,
	a_message_has_the_form_of_the_protocol,
	an_error_has_a_code_and_a_message,
	an_input_that_does_not_fit_says_where,
	given_definitions_decide,
	definitions_have_to_fit,
	messages_are_compressed_as_the_caller_does,
	a_message_has_a_limit,
	a_method_takes_one_message,
	a_call_ends_when_its_time_is_over,
	what_is_no_call_is_refused,
	a_browser_gets_the_status_in_the_body,
	calls_share_a_server,
	a_server_says_what_it_offers,
	an_answer_has_to_be_one_of_the_protocol,
)

name = "test.v1.Library"

memory_carries_every_call = () {
	protocols.verify((handlers, body) {
		http.fixed(grpc.handler(grpc.service(name, handlers)), () { body(grpc.client("http://library", name)) })
	})
}

the_network_carries_every_call = () {
	protocols.verify((handlers, body) {
		testing.real(() {
			server.serve(grpc.handler(grpc.service(name, handlers)), (address) {
				http.live(() { body(grpc.client(address, name)) })
			})
		})
	})
}

a_compressed_network_carries_every_call = () {
	protocols.verify((handlers, body) {
		testing.real(() {
			server.serve(grpc.handler(grpc.service(name, handlers)), (address) {
				http.live(() { body(grpc.client(address, name, compresses = #True())) })
			})
		})
	})
}

the_network_carries_who_calls = () {
	protocols.verify_callers((handlers, token, body) {
		testing.real(() {
			server.serve(grpc.handler(grpc.service(name, handlers)), (address) {
				http.live(() <- (client : http.#Http) { body(grpc.client(address, name)) <- (http.authorized(client, token)) })
			})
		})
	})
}

// ---- A library ----

#Book = (id = Int, title = String)

#NoSuchBook = (id = Int)
#Closed = ()

book = @schemas.of(#Book(id = schemas.int, title = schemas.string))

refusals = rpc.errors(@schemas.of(#NoSuchBook(id = schemas.int), #Closed()), arrays.of(("NoSuchBook", 404), ("Closed", 503)))

find_book = rpc.query(
	"find_book",
	@schemas.of((id = schemas.maximum(schemas.minimum(schemas.int, 1), 1000))),
	book,
	refusals,
	summary = "Finds a book by its number.",
)

watch_books = rpc.subscription("watch_books", @schemas.of((count = schemas.int)), book, refusals)

handlers = arrays.of(
	rpc.handle(
		find_book,
		  ((id = 2)) { raise(#NoSuchBook(id = 2)) }
		& ((id = 3)) { raise(#Closed()) }
		& ((id = 4)) {
			time.sleep(time.minutes(1))
			#Book(id = 4, title = "Late")
		}
		& ((id)) { #Book(id = id, title = "Emma") },
	),
	rpc.publish(watch_books, ((count), send) {
		arrays.each(arrays.range(0, count), (index) { send(#Book(id = index + 1, title = "Emma")) })
		raise(#Closed())
	}),
)

library = grpc.service(name, handlers)

find_path = "/test.v1.Library/FindBook"
watch_path = "/test.v1.Library/WatchBooks"

// #Arrived is what arrives for a call: the status and the headers of HTTP, the body, and the trailers.
#Arrived = (status = Int, headers = Array[(String, String)], body = Bytes, trailers = Array[(String, String)])

// send_call sends a call, and returns what arrives.
send_call = (
	path       : String,
	body       : Bytes,
	media_type : String = "application/grpc",
	headers    : Array[(String, String)] = arrays.of(),
	method     : String = "POST",
) <- (client : http.#Http) {
	request = http.request(method, "http://library" <> path, body = body, headers = arrays.append(arrays.of(("Content-Type", media_type)), headers))
	client.receive(request, (response) {
		received = queues.unbounded[Bytes]()
		trailers = response.body
			|> (stream : http.#Stream) { stream.chunks(received.offer) }
			 & (_ : String | Bytes | http.#Upgrade) {
				http.each_chunk(response, received.offer)
				arrays.of()
			 }
		received.close()
		#Arrived(status = response.status, headers = response.headers, body = bytes.concat(queues.drain(received)), trailers = trailers)
	})
}

// numbered returns a message whose field 1 is this small number, as it is written, with what comes before it.
numbered = (number : Int) { bytes.from_array(arrays.of(0, 0, 0, 0, 2, 8, number)) }

// ending returns how a call ended: the name of its code, and its message.
ending = (headers : Array[(String, String)]) {
	statuses.status_of(headers) |> options.map((status) { (statuses.name_of(status.code), status.message) })
}

// ---- Messages ----

a_document_describes_the_methods = () { testing.snapshot(grpc.document(library), "library.proto") }

a_message_has_the_form_of_the_protocol = () {
	http.fixed(grpc.handler(library), () {
		found = send_call(find_path, numbered(7))
		testing.equal(found.status, 200)
		testing.equal(http.header(http.#Response(status = 200, headers = found.headers, body = ""), "content-type"), #Some("application/grpc"))
		// The fields 1 and 2 of the answer, whose length comes first.
		testing.equal(bytes.to_array(found.body), arrays.of(0, 0, 0, 0, 8, 8, 7, 18, 4, 69, 109, 109, 97))
		testing.equal(found.trailers, arrays.of(("grpc-status", "0")))
		// The usual value is not written, and a subscription can have no answer.
		none = send_call(watch_path, bytes.from_array(arrays.of(0, 0, 0, 0, 0)))
		testing.equal(none.body, bytes.empty())
		testing.equal(ending(none.trailers), #Some(("UNAVAILABLE", "#Closed()")))
	})
}

an_error_has_a_code_and_a_message = () {
	http.fixed(grpc.handler(library), () {
		// A call without an answer has its status in the headers.
		found = send_call(find_path, numbered(2))
		testing.equal(found.status, 200)
		testing.equal(found.body, bytes.empty())
		testing.equal(ending(found.headers), #Some(("NOT_FOUND", "#NoSuchBook(id = 2)")))
		status = options.or_panic(statuses.status_of(found.headers))
		testing.equal(status.details, arrays.of(statuses.#Detail(type = "test.v1.NoSuchBook", value = bytes.from_array(arrays.of(8, 2)))))
		testing.equal(ending(send_call(find_path, numbered(3)).headers), #Some(("UNAVAILABLE", "#Closed()")))
	})
	testing.step("every status has a code", () {
		rows = arrays.of((400, 3), (401, 16), (403, 7), (404, 5), (409, 6), (422, 9), (429, 8), (500, 13), (501, 12), (503, 14), (504, 4))
		testing.each(rows, ((status, code)) { testing.equal(statuses.code_of(status), code) })
	})
	testing.step("a message is any text", () {
		testing.property(schemas.string, (message) {
			status = statuses.#Status(code = statuses.not_found, message = message, details = arrays.of())
			// Half of a surrogate pair is no character.
			whole = encoding.from_utf8_lossy(encoding.to_utf8(message))
			testing.equal(statuses.status_of(statuses.headers_of(status)), #Some(statuses.#Status(..status, message = whole)))
			testing.check(
				arrays.all(statuses.headers_of(status), (header) { regex.is_match(header.1, "^[ -~]*$") }),
				"A header holds what it cannot: " <> show(statuses.headers_of(status)),
			)
		})
	})
}

an_input_that_does_not_fit_says_where = () {
	http.fixed(grpc.handler(library), () {
		found = send_call(find_path, numbered(0))
		status = options.or_panic(statuses.status_of(found.headers))
		testing.equal(statuses.name_of(status.code), "INVALID_ARGUMENT")
		testing.equal(arrays.map(status.details, (detail) { detail.type }), arrays.of("google.rpc.BadRequest"))
		remote = grpc.client("http://library", name)
		issues = testing.raises(() { rpc.call(find_book, (id = 1001)) <- (remote) })
			|> (schemas.#Invalid(issues)) { arrays.map(issues, (issue) { issue.path }) }
			 & (other) { testing.fail("Expected '#Invalid', but got " <> show(other) <> ".") }
		testing.equal(issues, arrays.of("$.id"))
	})
}

// ---- Definitions ----

others = or_panic(() {
	protobuf.parse(strings.join(arrays.of(
		"syntax = \"proto3\";",
		"package other.v2;",
		"service Shelf {",
		"  rpc FindBook(Key) returns (Volume);",
		"  rpc WatchBooks(Key) returns (Volume);",
		"  rpc SendBooks(stream Volume) returns (Key);",
		"}",
		"message Key { reserved 1; int64 id = 5; }",
		"message Volume { string title = 9; int64 id = 4; string isbn = 2; }",
	), "\n"))
})

given_definitions_decide = () {
	shelf = grpc.service("other.v2.Shelf", arrays.take(handlers, 1), others)
	testing.equal(grpc.document(shelf), protobuf.document(others, "other.v2"))
	http.fixed(grpc.handler(shelf), () {
		found = send_call("/other.v2.Shelf/FindBook", bytes.from_array(arrays.of(0, 0, 0, 0, 2, 40, 7)))
		testing.equal(bytes.to_array(found.body), arrays.of(0, 0, 0, 0, 8, 32, 7, 74, 4, 69, 109, 109, 97))
		remote = grpc.client("http://library", "other.v2.Shelf", others)
		testing.equal(rpc.call(find_book, (id = 7)) <- (remote), #Book(id = 7, title = "Emma"))
		// The definitions of others do not say what an error is, so its code is all there is.
		testing.equal(
			testing.raises(() { rpc.call(find_book, (id = 2)) <- (remote) }),
			rpc.#Unexpected(status = 404, message = "NOT_FOUND: #NoSuchBook(id = 2)"),
		)
	})
}

definitions_have_to_fit = () {
	send_books = rpc.mutation("send_books", book, @schemas.of((id = schemas.int)))
	lend_book = rpc.mutation("lend_book", book, book)
	rows = arrays.of(
		(() { grpc.service("other.v2.Store", handlers, others) }, "grpc.service: the definitions have no service 'other.v2.Store'."),
		(
			() { grpc.service("other.v2.Shelf", arrays.of(rpc.handle(lend_book, (input) { input })), others) },
			"grpc.service: the service 'other.v2.Shelf' has no method for 'lend_book'.",
		),
		(
			() { grpc.service("other.v2.Shelf", arrays.of(rpc.handle(send_books, (input) { (id = input.id) })), others) },
			"grpc.service: the method 'SendBooks' takes several messages, which no procedure does.",
		),
		(
			() { grpc.service("other.v2.Shelf", handlers, others) },
			"grpc.service: 'watch_books' is a subscription, which does not fit how many messages 'WatchBooks' answers with.",
		),
	)
	testing.each(rows, ((body, message)) { testing.equal(testing.panics(body), message) })
	testing.step("a call names the client", () {
		http.fixed((_) { http.text("a page") }, () {
			remote = grpc.client("http://library", "other.v2.Shelf", others)
			testing.equal(
				testing.panics(() { rpc.call(lend_book, #Book(id = 1, title = "Emma")) <- (remote) }),
				"grpc.client: the service 'other.v2.Shelf' has no method for 'lend_book'.",
			)
		})
	})
}

// ---- Compression and limits ----

messages_are_compressed_as_the_caller_does = () {
	http.fixed(grpc.handler(library), () {
		message = bytes.from_array(arrays.of(8, 7))
		found = send_call(find_path, frames.from_message(message, is_compressed = #True()), headers = arrays.of(("grpc-encoding", "gzip")))
		testing.equal(arrays.find(found.headers, (header) { header.0 == "grpc-encoding" }), #Some(("grpc-encoding", "gzip")))
		testing.equal(bytes.at(found.body, 0), 1)
		testing.equal(
			options.map(encoding.from_gzip(bytes.skip(found.body, 5)), bytes.to_array),
			#Some(arrays.of(8, 7, 18, 4, 69, 109, 109, 97)),
		)
		// A caller can leave a message as it is, and then the answer says so.
		testing.equal(ending(send_call(find_path, numbered(7), headers = arrays.of(("grpc-encoding", "gzip"))).trailers), #Some(("OK", "")))
		testing.equal(
			ending(send_call(find_path, numbered(7), headers = arrays.of(("grpc-encoding", "br"))).headers),
			#Some(("UNIMPLEMENTED", "Messages can be compressed with gzip, and with nothing else.")),
		)
		testing.equal(
			ending(send_call(find_path, frames.from_message(message, is_compressed = #True())).headers),
			#Some(("INTERNAL", "A message is compressed, but no header says how.")),
		)
		broken = bytes.from_array(arrays.of(1, 0, 0, 0, 2, 8, 7))
		testing.equal(
			ending(send_call(find_path, broken, headers = arrays.of(("grpc-encoding", "gzip"))).headers),
			#Some(("INTERNAL", "A message is not compressed as it says.")),
		)
	})
}

a_message_has_a_limit = () {
	echo = rpc.query("echo", schemas.string, schemas.string)
	echoing = grpc.service(name, arrays.of(rpc.handle(echo, (input) { input })))
	text = strings.repeat("over and ", 1000)
	refused = rpc.#Unexpected(status = 429, message = "RESOURCE_EXHAUSTED: A message has more than 100 bytes, which is the limit.")
	testing.each(arrays.of((compresses = #False()), (compresses = #True())), ((compresses)) {
		http.fixed(grpc.handler(echoing, message_size = 100), () {
			testing.equal(testing.raises(() { rpc.call(echo, text) <- (grpc.client("http://library", name, compresses = compresses)) }), refused)
		})
		http.fixed(grpc.handler(echoing), () {
			testing.equal(testing.raises(() { rpc.call(echo, text) <- (grpc.client("http://library", name, compresses = compresses, message_size = 100)) }), refused)
		})
	})
}

a_method_takes_one_message = () {
	http.fixed(grpc.handler(library), () {
		rows = arrays.of(
			(bytes.concat(arrays.of(numbered(7), numbered(7))), "UNIMPLEMENTED", "The call has several messages, and the method takes one."),
			(bytes.empty(), "UNIMPLEMENTED", "The call has no message, and the method takes one."),
			(bytes.take(numbered(7), 6), "INTERNAL", "The body ends within a message."),
			(bytes.take(numbered(7), 3), "INTERNAL", "The body ends within a message."),
			(bytes.from_array(arrays.of(2, 0, 0, 0, 0)), "INTERNAL", "A message begins with 2, which has no meaning."),
		)
		testing.each(rows, ((body, code, message)) { testing.equal(ending(send_call(find_path, body).headers), #Some((code, message))) })
	})
}

a_call_ends_when_its_time_is_over = () {
	http.fixed(grpc.handler(library), () {
		ending_within = (limit : String) {
			ending(send_call(find_path, numbered(4), headers = arrays.of(("grpc-timeout", limit))).headers)
		}
		over = #Some(("DEADLINE_EXCEEDED", "The time for the call is over."))
		testing.each(arrays.of("0S", "59S", "59000m", "100u", "7n"), (limit) { testing.equal(ending_within(limit), over) })
		// The status of an answer comes after it.
		testing.each(arrays.of("61S", "2M", "1H"), (limit) { testing.equal(ending_within(limit), #None()) })
		testing.each(arrays.of("", "S", "1", "1s", "-1S", "123456789S"), (limit) {
			testing.equal(ending_within(limit), #Some(("INVALID_ARGUMENT", "'" <> limit <> "' is not a time.")))
		})
	})
}

what_is_no_call_is_refused = () {
	http.fixed(grpc.handler(library), () {
		testing.equal(send_call(find_path, numbered(7), media_type = "application/json").status, 415)
		testing.equal(send_call(find_path, numbered(7), media_type = "application/grpc+json").status, 415)
		testing.equal(send_call(find_path, bytes.empty(), method = "GET").status, 405)
		testing.equal(
			ending(send_call("/test.v1.Library/LendBook", numbered(7)).headers),
			#Some(("UNIMPLEMENTED", "There is no method '/test.v1.Library/LendBook'.")),
		)
	})
}

// ---- Beside others ----

a_browser_gets_the_status_in_the_body = () {
	http.fixed(grpc.handler(library), () {
		answer = arrays.of(0, 0, 0, 0, 8, 8, 7, 18, 4, 69, 109, 109, 97)
		last = arrays.append(arrays.of(128, 0, 0, 0, 16), bytes.to_array(encoding.to_utf8("grpc-status: 0\r\n")))
		plain = send_call(find_path, numbered(7), media_type = "application/grpc-web+proto")
		testing.equal(bytes.to_array(plain.body), arrays.append(answer, last))
		testing.equal(plain.trailers, arrays.of())
		sent = encoding.to_utf8(encoding.to_base64(numbered(7)))
		text = send_call(find_path, sent, media_type = "application/grpc-web-text")
		// Each part has its own end.
		testing.equal(
			encoding.from_utf8(text.body),
			#Some(encoding.to_base64(bytes.from_array(answer)) <> encoding.to_base64(bytes.from_array(last))),
		)
		testing.equal(
			ending(send_call(find_path, encoding.to_utf8("no text"), media_type = "application/grpc-web-text").headers),
			#Some(("INTERNAL", "The body is no Base64.")),
		)
		testing.equal(
			ending(send_call(find_path, numbered(2), media_type = "application/grpc-web").headers),
			#Some(("NOT_FOUND", "#NoSuchBook(id = 2)")),
		)
	})
}

calls_share_a_server = () {
	calls = grpc.handler(library)
	both = (request : http.#Request) { @if(grpc.is_call(request), calls(request), http.text("a page")) }
	http.fixed(both, () {
		testing.equal(http.body_text(http.get("http://library/")), "a page")
		testing.equal(rpc.call(find_book, (id = 7)) <- (grpc.client("http://library", name)), #Book(id = 7, title = "Emma"))
	})
}

a_server_says_what_it_offers = () {
	http.fixed(grpc.handler(library, grpc.reflection(library)), () {
		// The question 'list_services', which is the field 7, and one for the file of a method, which is the field 4.
		listing = bytes.from_array(arrays.of(58, 1, 42))
		symbol = "test.v1.Library.FindBook"
		finding = bytes.concat(arrays.of(bytes.from_array(arrays.of(34, strings.length(symbol))), encoding.to_utf8(symbol)))
		questions = bytes.concat(arrays.of(
			frames.from_message(listing, is_compressed = #False()),
			frames.from_message(finding, is_compressed = #False()),
		))
		testing.each(arrays.of("v1", "v1alpha"), (version) {
			found = send_call("/grpc.reflection." <> version <> ".ServerReflection/ServerReflectionInfo", questions)
			testing.equal(ending(found.trailers), #Some(("OK", "")))
			text = encoding.from_utf8_lossy(found.body)
			testing.each(arrays.of(name, "grpc.reflection.v1.ServerReflection", "FindBookRequest", "NoSuchBook"), (word) {
				testing.contains(text, word)
			})
		})
	})
}

// ---- The answers of others ----

an_answer_has_to_be_one_of_the_protocol = () {
	typed = (media_type : String) { arrays.of(("Content-Type", media_type)) }
	parts = (body : Bytes, trailers : Array[(String, String)]) {
		http.parts((write) {
			write(body)
			trailers
		})
	}
	answer = bytes.from_array(arrays.of(0, 0, 0, 0, 8, 8, 7, 18, 4, 69, 109, 109, 97))
	ok = arrays.of(("grpc-status", "0"))
	fine = typed("application/grpc")
	rows = arrays.of(
		("a page", 503, typed("text/html"), parts(answer, ok), 503, "UNAVAILABLE: The server answers with the status 503 of HTTP."),
		("no server of gRPC", 404, typed("text/html"), parts(answer, ok), 404, "UNIMPLEMENTED: The server answers with the status 404 of HTTP."),
		("another kind", 200, typed("text/html"), parts(answer, ok), 500, "UNKNOWN: The answer is of the kind 'text/html', and not one of gRPC."),
		(
			"another format",
			200,
			typed("application/grpc+json"),
			parts(answer, ok),
			500,
			"INTERNAL: The answer is of the kind 'application/grpc+json', and not one of gRPC.",
		),
		(
			"another compression",
			200,
			arrays.append(fine, arrays.of(("grpc-encoding", "br"))),
			parts(answer, ok),
			500,
			"INTERNAL: The answer is compressed with 'br'.",
		),
		("no status", 200, fine, parts(answer, arrays.of()), 500, "INTERNAL: The answer ends without a status."),
		("no answer", 200, fine, parts(bytes.empty(), ok), 404, "UNIMPLEMENTED: The call has no answer, and the method gives one."),
		(
			"several answers",
			200,
			fine,
			parts(bytes.concat(arrays.of(answer, answer)), ok),
			404,
			"UNIMPLEMENTED: The call has several answers, and the method gives one.",
		),
		("half an answer", 200, fine, parts(bytes.take(answer, 7), ok), 500, "INTERNAL: The body ends within a message."),
		("a code that nobody knows", 200, fine, parts(bytes.empty(), arrays.of(("grpc-status", "77"), ("grpc-message", "50% more"))), 500, "77: 50% more"),
	)
	testing.each(rows, ((_, status, headers, body, meaning, message)) {
		http.fixed((_) { http.#Response(status = status, headers = headers, body = body) }, () {
			found = testing.raises(() { rpc.call(find_book, (id = 7)) <- (grpc.client("http://library", name)) })
			testing.equal(found, rpc.#Unexpected(status = meaning, message = message))
		})
	})
	testing.step("a server can be out of reach", () {
		found = testing.real(() {
			http.live(() { testing.raises(() { rpc.call(find_book, (id = 7)) <- (grpc.client("http://127.0.0.1:1", name)) }) })
		})
		found |> (_ : rpc.#Unreachable) { () } & (other) { testing.fail("Expected '#Unreachable', but got " <> show(other) <> ".") }
	})
}
