// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// OTLP protobuf. The field numbers follow opentelemetry-proto, version 1.
// A batch of each signal has the same two envelopes, resource and scope.

(
	(bits_of, eight_bytes, four_bytes, tagged, varint) = std/data/protobuf/wire,
)

(
	Context,
	Level,
	Metric,
	span,
	message,
	measurement,
	batch,
)

// Context identifies the trace and the current span. A log outside a span has neither.
Context = (trace = Bytes, span = Bytes, flags = Int)

// Level is a level of the log.
Level = "debug" | "info" | "warn" | "error"

// Metric is the kind of one measurement.
Metric = "count" | "record" | "gauge"

join = (..fields : Bytes) -> Bytes { bytes.concat(arrays.of(..fields)) }

number = (field : Int, value : Int) -> Bytes { tagged(field, 0, varint(value)) }

fixed = (field : Int, value : Int) -> Bytes { tagged(field, 1, eight_bytes(value)) }

raw = (field : Int, value : Bytes) -> Bytes { tagged(field, 2, value) }

text = (field : Int, value : String) -> Bytes { raw(field, encoding.to_utf8(value)) }

any_value : (Any) -> Bytes =
	  (value : String) { text(1, value) }
	& (value : Bool) { number(2, @if(value, 1, 0)) }
	& (value : Int) { number(3, value) }
	& (value : Float) { fixed(4, bits_of(value)) }
	& (value : Bytes) { raw(7, value) }
	& (value) { text(1, show(value)) }

attribute = (field : Int, name : String, value : Any) -> Bytes {
	raw(field, join(text(1, name), raw(2, any_value(value))))
}

attributes = (field : Int, values : (.. = Any)) -> Bytes {
	pairs = maps.to_array(maps.of(..values))
	bytes.concat(arrays.map(pairs, ((name, value)) { attribute(field, name, value) }))
}

// span writes a finished span with its parent and the time it took.
span = (
	context : Context,
	parent  : Bytes,
	name    : String,
	kind    : Int,
	start   : Int,
	end     : Int,
	failed  : Bool,
	fields  : (.. = Data),
) -> Bytes {
	join(
		raw(1, context.trace),
		raw(2, context.span),
		raw(4, parent),
		text(5, name),
		number(6, kind),
		fixed(7, start),
		fixed(8, end),
		attributes(9, fields),
		@if(failed, raw(15, number(3, 2)), bytes.empty()),
		tagged(16, 5, four_bytes(context.flags)),
	)
}

severity : (Level) -> (Int, String) =
	  ("debug") { (5, "Debug") }
	& ("info") { (9, "Information") }
	& ("warn") { (13, "Warning") }
	& ("error") { (17, "Error") }

// message writes one log record with the context of its task.
message = (context : Context, now : Int, level : Level, body : String, fields : (.. = Any)) -> Bytes {
	(code, label) = severity(level)
	join(
		fixed(1, now),
		number(2, code),
		text(3, label),
		raw(5, text(1, body)),
		attributes(6, fields),
		tagged(8, 5, four_bytes(context.flags)),
		raw(9, context.trace),
		raw(10, context.span),
	)
}

// measurement writes counters and distributions as deltas. Each distribution point is a single sample in the
// unbounded bucket. A collector can combine these without losing the count, sum, minimum, or maximum.
measurement = (now : Int, kind : Metric, name : String, value : Int | Float, fields : (.. = Data)) -> Bytes {
	time = fixed(3, now)
	amount = value |> (count : Int) { fixed(6, count) } & (real : Float) { fixed(4, bits_of(real)) }
	point = raw(1, join(time, amount, attributes(7, fields)))
	delta = number(2, 1)
	metric = kind
		|> ("count") { raw(7, join(point, delta, number(3, 1))) }
		 & ("gauge") { raw(5, point) }
		 & ("record") {
			bits = value |> (n : Float) { bits_of(n) } & (n : Int) { bits_of(to_float(n)) }
			sample = join(attributes(1, fields), time, fixed(4, 1), fixed(5, bits), fixed(6, 1), fixed(11, bits), fixed(12, bits))
			raw(9, join(raw(1, sample), delta))
		 }
	join(text(1, name), metric)
}

// batch wraps records of one signal in the corresponding Export request.
batch = (service : String, records : Array[Bytes]) -> Bytes {
	resource = raw(1, attribute(1, "service.name", service))
	scope = raw(1, text(1, "i"))
	items = bytes.concat(arrays.map(records, (value) { raw(2, value) }))
	raw(1, join(resource, raw(2, join(scope, items))))
}
