// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Telemetry: what a program does, for machines to read, beside the messages of 'std/system/log': spans, which say how
// long a part of the work took and what it was a part of, and measurements. '#Telemetry' is the service that takes
// them. A function that records names it:
//
//     lend = (book : Int) <- (telemetry : #Telemetry) {
//         telemetry.span("lend", () { give(book) }, book = book)
//         telemetry.count("books.lent", 1)
//     }
//
// Use 'listen' to install a recorder for a call and its tasks. Without a recorder, running a span just runs its
// body. A test can keep the spans and measurements of a call with 'capture'.

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	(#Map) = std/collections/maps,
	std/concurrency/locals,
	(ensure) = std/concurrency/scopes,
	std/concurrency/states,
	(#None, #Some, Option) = std/options,
)

(
	#Telemetry(..),
	#Span(..),
	Measurement,
	live,
	listen,
	silent,
	capture,
)

// A #Telemetry takes the spans and measurements of a program. The labels after the arguments of its operations are
// attributes, which say what a span or a measurement is about, so that it can be searched and summed.
#Telemetry = (
	// Runs a function in a span, which is a part of the span in which it is called. A failure or a panic marks the span
	// as failed.
	span = [A, N](String, () <- (..N) -> A, .. = Data) <- (..N) -> A,
	// Adds attributes to the span that runs.
	annotate = (.. = Data) -> (),
	// Adds to a counter, which only goes up, such as the number of requests.
	count = (String, Int, .. = Data) -> (),
	// Records a value of a distribution, such as a duration in seconds or a size in bytes.
	record = (String, Float, .. = Data) -> (),
	// Sets a value that goes up and down, such as the length of a queue.
	gauge = (String, Float, .. = Data) -> (),
)

// A #Span is a span that 'capture' keeps: its name, the name of the span of which it is a part, whether it failed, and
// its attributes.
#Span = (name = String, parent = Option[String], failed = Bool, attributes = (.. = Data))

// A Measurement is what 'capture' keeps of a measurement: its name, its value, and its attributes, such as
// '("books.lent", 1, shelf = 3)'.
Measurement = (String, Int | Float, .. = Data)

// live returns the recorder installed by the caller, if any.
live = () <- (_ : #Foreign) -> #Telemetry {
	options.default_value(recorder.get(), unobserved)
}

recorder = locals.new[Option[#Telemetry]](#None())

// listen runs 'body' with a recorder that 'live' also sees in child tasks.
listen = [A, N](service : #Telemetry, body : () <- (..N, #Telemetry) -> A) -> A {
	recorder.run(#Some(service), () { body() <- (service) })
}

// silent runs 'body' with telemetry that keeps nothing.
silent = [A, N](body : () <- (..N, #Telemetry) -> A) -> A { listen(unobserved, body) }

unobserved = #Telemetry(
	span     = [B, M](_ : String, inner : () <- (..M) -> B, .. = _ : Data) -> B { inner() },
	annotate = (..) { () },
	count    = (_, _, ..) { () },
	record   = (_, _, ..) { () },
	gauge    = (_, _, ..) { () },
)

// What 'capture' knows: the number of the next span, the spans that run and those that have ended, and what was
// measured. A span is known by its number.
#Recording = (
	next     = Int,
	running  = #Map[Int, (name = String, parent = Option[Int], attributes = (.. = Data))],
	names    = #Map[Int, String],
	ended    = List[#Span],
	measured = List[Measurement],
)

// capture runs 'body' with telemetry that keeps everything, and returns it with the result of 'body': the spans in the
// order in which they end, and the measurements in the order in which they are made.
capture = [A, N](
	body : () <- (..N, #Telemetry) -> A,
) -> (value = A, spans = Array[#Span], measurements = Array[Measurement]) {
	// The number of the span that runs in a task and in the tasks that it starts.
	current = locals.new[Option[Int]](#None())
	start : #Recording = #Recording(next = 1, running = maps.empty(), names = maps.empty(), ended = #Nil(), measured = #Nil())
	states.cell(start, (get, _, change) {
		here = current.get
		measure = (measurement : Measurement) {
			_ = change((recording) { #Recording(..recording, measured = #Cons(measurement, recording.measured)) })
			()
		}
		finish = (number : Int, failed : Bool) {
			_ = change((recording) {
				maps.get(recording.running, number)
				|> (#Some((name, parent, attributes))) {
					above = options.flat_map(parent, (parent) { maps.get(recording.names, parent) })
					span = #Span(name = name, parent = above, failed = failed, attributes = attributes)
					#Recording(..recording, running = maps.remove(recording.running, number), ended = #Cons(span, recording.ended))
				}
				 & (#None()) { recording }
			})
			()
		}
		value = body() <- (#Telemetry(
			span = [B, M](name : String, inner : () <- (..M) -> B, .. = attributes : Data) -> B {
				parent = here()
				number = change((recording) {
					running = maps.insert(
						recording.running,
						recording.next,
						(name = name, parent = parent, attributes = attributes),
					)
					names = maps.insert(recording.names, recording.next, name)
					#Recording(..recording, next = recording.next + 1, running = running, names = names)
				}).next - 1
				states.cell(initial = #True(), (failed : () -> Bool, mark : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) -> B {
					ensure(
						() -> B {
							result = current.run(#Some(number), inner)
							mark(#False())
							result
						},
						() { finish(number, failed()) },
					)
				})
			},
			annotate = (.. = attributes : Data) {
				options.each(here(), (number) {
					_ = change((recording) {
						maps.get(recording.running, number)
						|> (#Some(span)) {
							more = (name = span.name, parent = span.parent, attributes = (..span.attributes, ..attributes))
							#Recording(..recording, running = maps.insert(recording.running, number, more))
						}
						 & (#None()) { recording }
					})
					()
				})
			},
			count  = (name, amount, .. = attributes : Data) { measure((name, amount, ..attributes)) },
			record = (name, value, .. = attributes : Data) { measure((name, value, ..attributes)) },
			gauge  = (name, value, .. = attributes : Data) { measure((name, value, ..attributes)) },
		))
		last = get()
		(
			value        = value,
			spans        = arrays.reverse(lists.to_array(last.ended)),
			measurements = arrays.reverse(lists.to_array(last.measured)),
		)
	})
}
