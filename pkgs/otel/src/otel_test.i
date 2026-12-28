// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// A collector of the test receives what the program sends over a network, and the test reads what it has received.

(
	otel/otel,
	std/collections/arrays,
	std/concurrency/queues,
	bytes = (Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/protobuf,
	std/data/schemas,
	std/http/server,
	(#None) = std/options,
	(#Log) = std/system/log,
	telemetry = (#Telemetry) = std/system/telemetry,
	std/testing,
)

(
	a_program_sends_what_it_records,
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

a_program_sends_what_it_records = () {
	testing.real(() {
		received = queues.unbounded[(String, Bytes)]()
		collector = (request : #Request) -> #Response {
			received.offer((http.path(request), http.body_bytes(request)))
			http.bytes(bytes.empty(), media_type = "application/x-protobuf")
		}
		server.serve(collector, (address) {
			otel.run("test-service", () <- (telemetry : #Telemetry, log : #Log) {
				telemetry.span("probe span", () { log.info("probe message", book = 3) })
				telemetry.count("probe.count", 1)
			}, endpoint = address)
		})
		received.close()
		all = queues.drain(received)
		// Whether something sent to 'path' has the text, which protobuf writes as it is.
		sent = (path : String, text : String) -> Bool {
			arrays.exists(all, ((to : String, body : Bytes)) -> Bool {
				to == path && bytes.index_of(body, encoding.to_utf8(text), 0) != #None()
			})
		}
		testing.equal(
			(sent("/v1/traces", "probe span"), sent("/v1/logs", "probe message"), sent("/v1/metrics", "probe.count")),
			(#True(), #True(), #True()),
		)
		testing.equal((sent("/v1/traces", "test-service"), sent("/v1/logs", "book")), (#True(), #True()))
	})
}

a_request_belongs_to_the_trace_of_who_makes_it = () {
	testing.real(() {
		received = queues.unbounded[Bytes]()
		collector = (request : #Request) -> #Response {
			@if(http.path(request) == "/v1/traces", received.offer(http.body_bytes(request)), ())
			http.bytes(bytes.empty(), media_type = "application/x-protobuf")
		}
		server.serve(collector, (to) {
			otel.run("test-service", () <- (telemetry : #Telemetry) {
				answering = (_ : #Request) -> #Response { telemetry.span("answering", () { http.text("hi") }) }
				server.serve(answering, (address) {
					http.live(() {
						telemetry.span("calling", () {
							_ = http.get(address)
							()
						})
					})
				})
			}, endpoint = to)
		})
		received.close()
		spans = arrays.flat_map(queues.drain(received), (body) {
			message = protobuf.decode(protobuf.message(sent_spans, "Traces"), body)
			arrays.flat_map(message.resource_spans, (resource) { arrays.flat_map(resource.scope_spans, (scope) { scope.spans }) })
		})
		named = (name : String) { options.or_panic(arrays.find(spans, (found) { found.name == name })) }
		above = (id : bytes.Bytes) { options.or_panic(arrays.find(spans, (found) { found.span_id == id })) }
		// The server span of .NET, whose parent is the request of the client, which is made in 'calling'.
		answering = named("answering")
		server_span = above(answering.parent_span_id)
		client_span = above(server_span.parent_span_id)
		calling = above(client_span.parent_span_id)
		testing.equal((calling.name, answering.trace_id == calling.trace_id), ("calling", #True()))
	})
}
