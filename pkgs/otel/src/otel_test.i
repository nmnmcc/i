// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// A collector of the test receives what the program sends over a network, and the test reads what it has received.

(
	otel/otel,
)

(
	a_program_sends_what_it_records,
	each_level_of_the_log_has_its_severity,
	a_debug_message_is_sent_only_if_asked_for,
	a_request_belongs_to_the_trace_of_who_makes_it,
)

// The parts of the message of OTLP that the test reads, whose fields are numbered in the order of the members.
span = @schemas.of((
	trace_id       = schemas.bytes,
	span_id        = schemas.bytes,
	trace_state    = schemas.string,
	parent_span_id = schemas.bytes,
	name           = schemas.string,
))

sent_spans = @schemas.of((resource_spans = schemas.array(@schemas.of((
	resource    = schemas.bytes,
	scope_spans = schemas.array(@schemas.of((scope = schemas.bytes, spans = schemas.array(span)))),
)))))

// Runs 'body' in 'otel.live' with 'I_LOG' as 'log_level', and returns what the collector of the test receives: each
// request with its path.
collected = (
	body      : () <- (#Network, #Log, #Telemetry, #Fail[http.HttpError | server.#ListenFailed]) -> (),
	log_level : Option[String] = #None(),
) {
	testing.real(() <- (process : #Process) {
		received = queues.unbounded[(String, Bytes)]()
		collector = (request : #Request) -> #Response {
			received.offer((http.path(request), http.body_bytes(request)))
			http.bytes(bytes.empty(), media_type = "application/x-protobuf")
		}
		leveled = #Process(..process, variable = (name) { @if(name == "I_LOG", log_level, process.variable(name)) })
		server.serve(collector, (address) { otel.live("test-service", body, endpoint = address) <- (leveled) })
		received.close()
		queues.drain(received)
	})
}

// Whether something that was sent to 'path' has the text, which protobuf writes as it is.
is_sent = (received : Array[(String, Bytes)], path : String, text : String) -> Bool {
	arrays.exists(received, ((to, body)) {
		to == path && options.is_some(bytes.index_of(body, encoding.to_utf8(text), from = 0))
	})
}

// Whether a log that was sent has the message after the severity, which OTLP writes before the body of a record.
has_severity = (received : Array[(String, Bytes)], severity : String, message : String) -> Bool {
	find = (body : Bytes, text : String) { bytes.index_of(body, encoding.to_utf8(text), from = 0) }
	arrays.exists(received, ((path, body)) {
		(path, find(body, severity), find(body, message))
		|> (("/v1/logs", #Some(start), #Some(end)) ? end > start && end - start < 20) { #True() }
		 & (_) { #False() }
	})
}

a_program_sends_what_it_records = () {
	sent = collected(() <- (telemetry : #Telemetry, log : #Log) {
		telemetry.span("probe span", () { log.info("probe message", book = 3) })
		telemetry.count("probe.count", 1)
	})
	expected = arrays.of(
		("/v1/traces", "probe span"),
		("/v1/traces", "test-service"),
		("/v1/logs", "probe message"),
		("/v1/logs", "book"),
		("/v1/metrics", "probe.count"),
	)
	testing.equal(arrays.filter(expected, ((path, text)) { not(is_sent(sent, path, text)) }), arrays.of())
}

each_level_of_the_log_has_its_severity = () {
	sent = collected(() <- (log : #Log) {
		log.debug("a detail")
		log.info("a fact")
		log.warn("a doubt")
		log.error("a failure")
	}, log_level = #Some("debug"))
	expected = arrays.of(
		("Debug", "a detail"),
		("Information", "a fact"),
		("Warning", "a doubt"),
		("Error", "a failure"),
	)
	testing.equal(
		arrays.filter(expected, ((severity, message)) { not(has_severity(sent, severity, message)) }),
		arrays.of(),
	)
}

a_debug_message_is_sent_only_if_asked_for = () {
	sent = collected(() <- (log : #Log) { log.debug("a detail") })
	testing.check(not(is_sent(sent, "/v1/logs", "a detail")), "A debug message was sent without 'I_LOG'.")
}

a_request_belongs_to_the_trace_of_who_makes_it = () {
	sent = collected(() <- (telemetry : #Telemetry, _ : #Network) {
		answering = (_ : #Request) -> #Response { telemetry.span("answering", () { http.text("hi") }) }
		server.serve(answering, (address) {
			http.live(() {
				telemetry.span("calling", () {
					_ = http.get(address)
					()
				})
			})
		})
	})
	spans = arrays.flat_map(sent, ((path, body)) {
		@if(path == "/v1/traces", {
			message = protobuf.decode(protobuf.message(sent_spans, "Traces"), body)
			arrays.flat_map(message.resource_spans, (resource) {
				arrays.flat_map(resource.scope_spans, (scope) { scope.spans })
			})
		}, arrays.of())
	})
	named = (name : String) { options.or_panic(arrays.find(spans, (found) { found.name == name })) }
	above = (id : Bytes) { options.or_panic(arrays.find(spans, (found) { found.span_id == id })) }
	// The server span of .NET, whose parent is the request of the client, which is made in 'calling'.
	answering = named("answering")
	server_span = above(answering.parent_span_id)
	client_span = above(server_span.parent_span_id)
	calling = above(client_span.parent_span_id)
	testing.equal(calling.name, "calling")
	testing.equal(answering.trace_id, calling.trace_id)
}
