// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// A bounded buffer and one task per exporter. A slow collector can lose records without delaying the application.

(
	otel/format,
	std/rpc/grpc/frames,
)

(
	Report,
	run,
)

--- c
live_values : () -> Int = otel_values

--- i
Signal = "traces" | "logs" | "metrics"

// Report queues a record of one signal.
Report = (Signal, Bytes) -> ()

Record = (Signal, Bytes)
Batch = (count = Int, items = List[Record])
Destination = (address = String, headers = Array[(String, String)], grpc = Bool, gzip = Bool, timeout = time.#Duration)

empty : Batch = (count = 0, items = #Nil())

service_of : (Signal) -> String =
	  ("traces") { "trace.v1.TraceService" }
	& ("logs") { "logs.v1.LogsService" }
	& ("metrics") { "metrics.v1.MetricsService" }

headers_of = (text : String) -> Array[(String, String)] {
	arrays.choose(strings.split(text, ","), (entry) {
		strings.index_of(entry, "=")
		|> (#Some(at) ? at > 0) {
			name = strings.trim(strings.take(entry, at))
			options.map(encoding.from_url(strings.trim(strings.skip(entry, at + 1))), (value) { (name, value) })
		}
		 & (_) { #None() }
	})
}

destination = (signal : Signal, endpoint : String) <- (process : #Process) -> Destination {
	variable = (name : String) { process.variable("OTEL_EXPORTER_OTLP_" <> name) }
	specific = (name : String) { variable(strings.to_upper(signal) <> "_" <> name) }
	setting = (name : String) { options.default_value(options.or_else(specific(name), variable(name)), "") }
	grpc = setting("PROTOCOL") == "grpc"
	gzip = setting("COMPRESSION") == "gzip"
	standard = @if(grpc, "http://localhost:4317", "http://localhost:4318")
	base = @if(endpoint == "", options.default_value(variable("ENDPOINT"), standard), endpoint)
	root = @if(strings.ends_with(base, "/"), strings.take(base, strings.length(base) - 1), base)
	url = @if(endpoint == "", specific("ENDPOINT"), #None())
	address = @if(grpc, {
		host = options.default_value(url, root)
		strings.replace(host, "http://", "h2c://") <> "/opentelemetry.proto.collector." <> service_of(signal) <> "/Export"
	}, options.default_value(url, root <> "/v1/" <> signal))
	content = @if(grpc, "application/grpc", "application/x-protobuf")
	type = arrays.of(("Content-Type", content))
	compression = @if(gzip, arrays.of((@if(grpc, "grpc-encoding", "Content-Encoding"), "gzip")), arrays.of())
	headers = arrays.concat(arrays.of(type, compression, headers_of(setting("HEADERS"))))
	wait = options.default_value(strings.parse_int(setting("TIMEOUT")), 10000)
	(address = address, headers = headers, grpc = grpc, gzip = gzip, timeout = time.milliseconds(wait))
}

send = (target : Destination, service : String, values : Array[Bytes]) <- (_ : #Clock, _ : #Http) {
	@if(arrays.is_empty(values), (), {
		message = format.batch(service, values)
		payload = @if(target.gzip && not(target.grpc), encoding.to_gzip(message), message)
		body = @if(target.grpc, frames.from_message(payload, target.gzip), payload)
		_ = tasks.timeout(target.timeout, () { catch(() { http.post(target.address, body, headers = target.headers) }) })
		()
	})
}

records = (batch : Array[Record], signal : Signal) -> Array[Bytes] {
	arrays.choose(batch, ((kind, value)) { @if(kind == signal, #Some(value), #None()) })
}

// A full batch wakes the worker. Closing the notification queue delivers the last partial batch as well.
export = (
	service : String,
	notify  : queues.#Queue[()],
	take    : () -> Array[Record],
	traces  : Destination,
	logs    : Destination,
	metrics : Destination,
) <- (timer : #Clock, _ : #Http, _ : #Foreign) -> () {
	next = tasks.timeout(time.seconds(1), notify.take)
	batch = take()
	send(traces, service, records(batch, "traces"))
	send(logs, service, records(batch, "logs"))
	now = timer.now() * 1000000
	gauge = format.measurement(now, "gauge", "i.runtime.values", live_values(), ())
	send(metrics, service, arrays.append(records(batch, "metrics"), arrays.of(gauge)))
	next
	|> (#Some(#None())) { () }
	 & (_) { export(service, notify, take, traces, logs, metrics) }
}

// run calls 'body' with a function that records values, and flushes even if the call fails.
run = [A, N](service : String, endpoint : String, body : (Report) <- (..N) -> A) <- (
	_ : #Network,
	_ : #Foreign,
	_ : #Process,
) -> A {
	traces = destination("traces", endpoint)
	logs = destination("logs", endpoint)
	metrics = destination("metrics", endpoint)
	timer = clock.live()
	in_program = core.bound(body)
	notify = queues.dropping[()](1)
	(result, _) = states.run(empty, () <- (state : #State[Batch]) -> A {
		record = (signal : Signal, value : Bytes) {
			batch = state.update((previous) {
				@if(previous.count >= 2048, previous, (count = previous.count + 1, items = #Cons((signal, value), previous.items)))
			})
			@if(batch.count == 512, notify.offer(()), ())
		}
		take = () { arrays.reverse(lists.to_array(states.modify((batch : Batch) { (empty, batch.items) }) <- (state))) }
		scopes.run(() -> A {
			worker = tasks.start(() {
				http.live(() { export(service, notify, take, traces, logs, metrics) <- (timer) })
			})
			ensure(() { in_program(record) }, () {
				notify.close()
				_ = worker.await()
				()
			})
		})
	})
	result
}
