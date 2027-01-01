// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Sends the spans, measurements, and messages of a program to a collector of OpenTelemetry, such as the OpenTelemetry
// Collector, Jaeger, or Grafana, with the protocol OTLP:
//
//     greet = (_ : #Request) -> #Response { http.text("Hello") }
//
//     main = () { otel.live("greeter", () { server.listen(greet, 8080) }) }

(
	otel/exporter,
	otel/format,
	std/concurrency/locals,
	std/http/tracing,
)

(
	live,
)

Attributes = (.. = Data)
Current = (context = format.Context, annotate = (Attributes) -> ())

outside : format.Context = (trace = bytes.empty(), span = bytes.empty(), flags = 1)

// Version 00 has fixed-width identifiers. An invalid or missing header starts a new trace.
incoming = (header : String) -> format.Context {
	parts = strings.split(header, "-")
	@if(strings.length(header) == 55 && arrays.length(parts) == 4 && arrays.at(parts, 0) == "00", {
		trace = encoding.from_hex(arrays.at(parts, 1))
		span = encoding.from_hex(arrays.at(parts, 2))
		flags = encoding.from_hex(arrays.at(parts, 3))
		(trace, span, flags)
		|> ((#Some(t), #Some(s), #Some(f)) ? bytes.length(t) == 16 && bytes.length(s) == 8 && bytes.length(f) == 1) {
			@if(
				encoding.to_hex(t) == strings.repeat("0", 32) || encoding.to_hex(s) == strings.repeat("0", 16),
				outside,
				(trace = t, span = s, flags = bytes.at(f, 0)),
			)
		}
		 & (_) { outside }
	}, outside)
}

outgoing = (context : format.Context) -> String {
	flags = encoding.to_hex(bytes.from_array(arrays.of(context.flags)))
	"00-" <> encoding.to_hex(context.trace) <> "-" <> encoding.to_hex(context.span) <> "-" <> flags
}

// live calls 'body' with telemetry and a log whose records also go to the collector at 'endpoint', as those of
// 'service'. Without an endpoint, the variables of the environment say where. What is still waiting is sent when
// 'body' returns or fails. A message of the level 'debug' is sent only if 'I_LOG' is 'debug'.
live = [A, N](service : String, body : () <- (..N, #Log, #Telemetry) -> A, endpoint : String = "") <- (
	log     : #Log,
	process : #Process,
	_       : #Network,
	_       : #Foreign,
) -> A {
	verbose = process.variable("I_LOG") == #Some("debug")
	timer = clock.live()
	chance = random.live()
	now = () -> Int { timer.now() * 1000000 }
	initial : Current = (context = outside, annotate = (_ : Attributes) { () })
	here = locals.new(initial)

	exporter.run(service, endpoint, (report : exporter.Report) -> A {
		measure = (kind : format.Metric, name : String, value : Int | Float, fields : Attributes) {
			report("metrics", format.measurement(now(), kind, name, value, fields))
		}
		span = [B, M](
			name   : String,
			kind   : Int,
			parent : format.Context,
			fields : Attributes,
			inner  : () <- (..M) -> B,
		) -> B {
			trace = @if(bytes.is_empty(parent.trace), random.bytes(16) <- (chance), parent.trace)
			context = (trace = trace, span = random.bytes(8) <- (chance), flags = parent.flags)
			started = now()
			start : (fields = Attributes, failed = Bool) = (fields = fields, failed = #True())
			states.cell(start, (get, _, change) -> B {
				annotate = (more : Attributes) {
					_ = change((before) { (fields = (..before.fields, ..more), failed = before.failed) })
					()
				}
				ensure(
					() -> B {
						value = here.run((context = context, annotate = annotate), inner)
						_ = change((before) { (fields = before.fields, failed = #False()) })
						value
					},
					() {
						finished = now()
						last = get()
						@if(context.flags % 2 == 1, {
							report("traces", format.span(context, parent.span, name, kind, started, finished, last.failed, last.fields))
						}, ())
						@if(kind == 1, (), {
							metric = @if(kind == 2, "http.server.request.duration", "http.client.request.duration")
							measure("record", metric, to_float(finished - started) / 1000000000.0, last.fields)
						})
					},
				)
			})
		}
		tracer = [B, M](method : String, parent : Option[String], inner : (String) <- (..M) -> B) -> B {
			fields = (method = method)
			parent
			|> (#Some(header)) { span(method, 2, incoming(header), fields, () { inner("") }) }
			 & (#None()) { span(method, 3, here.get().context, fields, () { inner(outgoing(here.get().context)) }) }
		}
		recorder = #Telemetry(
			span = [B, M](name : String, inner : () <- (..M) -> B, .. = attrs : Data) -> B {
				span(name, 1, here.get().context, attrs, inner)
			},
			annotate = (.. = fields : Data) { here.get().annotate(fields) },
			count    = (name, value, .. = fields : Data) { measure("count", name, value, fields) },
			record   = (name, value, .. = fields : Data) { measure("record", name, value, fields) },
			gauge    = (name, value, .. = fields : Data) { measure("gauge", name, value, fields) },
		)
		forward = (level : format.Level, message : String, fields : (.. = Any)) {
			report("logs", format.message(here.get().context, now(), level, message, fields))
		}
		logger = #Log(
			debug = (message, .. = fields) {
				@if(verbose, forward("debug", message, fields), ())
				log.debug(message, ..fields)
			},
			info = (message, .. = fields) {
				forward("info", message, fields)
				log.info(message, ..fields)
			},
			warn = (message, .. = fields) {
				forward("warn", message, fields)
				log.warn(message, ..fields)
			},
			error = (message, .. = fields) {
				forward("error", message, fields)
				log.error(message, ..fields)
			},
		)
		tracing.listen(tracer, () { telemetry.listen(recorder, () -> A { body() <- (logger, recorder) }) })
	})
}
