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
// 'main' receives 'live', which records with the diagnostics of .NET, as the source and the meter 'i'. Nothing happens
// unless something listens, such as 'dotnet-counters' or the package 'opentelemetry', which sends the spans and
// measurements on in the format of OpenTelemetry. The requests of 'std/http' belong to the span in which they are made,
// and those that 'std/http/server' answers to the span of the program that made them, because .NET sends the header
// 'traceparent' of W3C. A test keeps what a function records with 'capture'.

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	(#Map) = std/collections/maps,
	(ensure) = std/concurrency/scopes,
	std/concurrency/states,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(
	#Telemetry(..),
	#Span(..),
	Measurement,
	live,
	silent,
	capture,
)

--- csharp
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Diagnostics.Metrics;
using System.Threading.Tasks;
using I.Runtime;

private static readonly ActivitySource Source = new("i");
private static readonly Meter Measured = new("i");
private static readonly ConcurrentDictionary<string, Counter<long>> Counters = new();
private static readonly ConcurrentDictionary<string, Histogram<double>> Histograms = new();
private static readonly ConcurrentDictionary<string, Gauge<double>> Gauges = new();

// Numbers, texts, and truths as they are, and any other value as it is shown.
private static object Plain(object value) =>
    value is long or double or string ? value : Operations.IsBool(value) ? Operations.IsTrue(value) : Runtime.Show(value);

private static TagList Tags(object attributes)
{
    var set = (SetValue)attributes;
    var tags = new TagList();
    for (var i = 0; i < set.Shape.Labels.Length; i++)
        tags.Add(set.Shape.Labels[i], Plain(set.Fields[set.Shape.Positions + i]));
    return tags;
}

private static void Annotate(Activity span, object attributes)
{
    foreach (var (key, value) in Tags(attributes)) span?.SetTag(key, value);
}

// The name of what was raised, such as '#NotFound', without its values, which can be secrets.
private static string Kind(object raised) =>
    raised is SetValue { Shape.Name: { Length: > 0 } name } ? name : raised?.GetType().Name ?? "failure";

public static async ValueTask<R> RunInSpan<R>(string name, object attributes, Func<ValueTask<R>> body)
{
    using var span = Source.StartActivity(name);
    Annotate(span, attributes);
    try
    {
        return await body();
    }
    catch (FailureException failure) when (span is not null)
    {
        span.SetTag("error.type", Kind(failure.Raised));
        span.SetStatus(ActivityStatusCode.Error);
        throw;
    }
    catch (Exception panic) when (span is not null && panic is not OperationCanceledException)
    {
        span.SetStatus(ActivityStatusCode.Error, panic.Message);
        throw;
    }
}

public static void AnnotateCurrent(object attributes) => Annotate(Activity.Current, attributes);

public static void AddToCounter(string name, long amount, object attributes) =>
    Counters.GetOrAdd(name, n => Measured.CreateCounter<long>(n)).Add(amount, Tags(attributes));

public static void RecordValue(string name, double value, object attributes) =>
    Histograms.GetOrAdd(name, n => Measured.CreateHistogram<double>(n)).Record(value, Tags(attributes));

public static void SetGauge(string name, double value, object attributes) =>
    Gauges.GetOrAdd(name, n => Measured.CreateGauge<double>(n)).Record(value, Tags(attributes));

--- i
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

// live returns the telemetry of .NET, which anything in the program that listens receives.
live = () <- (foreign : #Foreign) -> #Telemetry {
	#Telemetry(
		span = [A, N](name : String, body : () <- (..N) -> A, .. = attributes : Data) -> A {
			run_in_span(name, attributes, body) <- (foreign)
		},
		annotate = (.. = attributes : Data) { annotate_current(attributes) <- (foreign) },
		count    = (name, amount, .. = attributes : Data) { add_to_counter(name, amount, attributes) <- (foreign) },
		record   = (name, value, .. = attributes : Data) { record_value(name, value, attributes) <- (foreign) },
		gauge    = (name, value, .. = attributes : Data) { set_gauge(name, value, attributes) <- (foreign) },
	)
}

// silent runs 'body' with telemetry that keeps nothing.
silent = [A, N](body : () <- (..N, #Telemetry) -> A) -> A {
	body() <- (#Telemetry(
		span     = [B, M](_ : String, inner : () <- (..M) -> B, .. = _ : Data) -> B { inner() },
		annotate = (..) { () },
		count    = (_, _, ..) { () },
		record   = (_, _, ..) { () },
		gauge    = (_, _, ..) { () },
	))
}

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
	current = scoped(#None())
	start : #Recording = #Recording(next = 1, running = maps.empty(), names = maps.empty(), ended = #Nil(), measured = #Nil())
	states.cell(start, (get, _, change) {
		here = () -> Option[Int] { value_of(current) |> (number : Int) { #Some(number) } & (_) { #None() } }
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
							result = run_with_value(current, number, inner)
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
--- csharp pure
using System;
using System.Threading.Tasks;
using I.Runtime;

public static object Scoped(object value) => new Ambient(value);

public static object ValueOf(object ambient) => ((Ambient)ambient).Value;

public static ValueTask<R> RunWithValue<R>(object ambient, object value, Func<ValueTask<R>> body) =>
    ((Ambient)ambient).During(value, body);
