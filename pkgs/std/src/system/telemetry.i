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
	(#Cons, #Nil, List, to_array) = std/collections/lists,
	(#Map) = std/collections/maps,
	(ensure) = std/concurrency/scopes,
	(cell) = std/concurrency/states,
	(csharp) = std/languages,
	(#None, #Some) = std/options,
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

public static async ValueTask<R> SpanOf<R>(string name, object attributes, Func<ValueTask<R>> body)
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

public static void AttributesOf(object attributes) => Annotate(Activity.Current, attributes);

public static void CountOf(string name, long amount, object attributes) =>
    Counters.GetOrAdd(name, n => Measured.CreateCounter<long>(n)).Add(amount, Tags(attributes));

public static void RecordOf(string name, double value, object attributes) =>
    Histograms.GetOrAdd(name, n => Measured.CreateHistogram<double>(n)).Record(value, Tags(attributes));

public static void SetOf(string name, double value, object attributes) =>
    Gauges.GetOrAdd(name, n => Measured.CreateGauge<double>(n)).Record(value, Tags(attributes));

--- i
// What takes the spans and measurements of a program. The labels after the arguments are attributes, which say what a
// span or a measurement is about, so that it can be searched and summed.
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

// A span that 'capture' keeps: its name, the name of the span of which it is a part, or an empty text, whether it
// failed, and its attributes.
#Span = (name = String, parent = String, failed = Bool, attributes = (.. = Data))

// A measurement that 'capture' keeps: its name, its value, and its attributes, such as '("books.lent", 1, shelf = 3)'.
Measurement = (String, Int | Float, .. = Data)

// The telemetry of .NET, which anything in the program that listens receives.
live = () <- (foreign : #Foreign) -> #Telemetry {
	#Telemetry(
		span = [A, N](name : String, body : () <- (..N) -> A, .. = attributes : Data) -> A {
			span_of(name, attributes, body) <- (foreign)
		},
		annotate = (.. = attributes : Data) { attributes_of(attributes) <- (foreign) },
		count    = (name : String, amount : Int, .. = attributes : Data) { count_of(name, amount, attributes) <- (foreign) },
		record   = (name : String, value : Float, .. = attributes : Data) { record_of(name, value, attributes) <- (foreign) },
		gauge    = (name : String, value : Float, .. = attributes : Data) { set_of(name, value, attributes) <- (foreign) },
	)
}

// Runs 'body' with telemetry that keeps nothing.
silent = [A, N](body : () <- (..N, #Telemetry) -> A) -> A {
	body() <- (#Telemetry(
		span     = [B, M](_ : String, inner : () <- (..M) -> B, .. = _ : Data) -> B { inner() },
		annotate = (..) { () },
		count    = (_ : String, _ : Int, ..) { () },
		record   = (_ : String, _ : Float, ..) { () },
		gauge    = (_ : String, _ : Float, ..) { () },
	))
}

// What 'capture' knows: the number of the next span, the spans that run and those that have ended, and what was
// measured. A span is known by its number, and the span of which it is a part by the number of that one, or 0.
#Kept = (
	next     = Int,
	running  = #Map[Int, (name = String, parent = Int, attributes = (.. = Data))],
	names    = #Map[Int, String],
	ended    = List[#Span],
	measured = List[Measurement],
)

// Runs 'body' with telemetry that keeps everything: the spans in the order in which they end, and the measurements in
// the order in which they are made.
capture = [A, N](body : () <- (..N, #Telemetry) -> A) -> (value = A, spans = Array[#Span], measurements = Array[Measurement]) {
	// The number of the span that runs in a task and in the tasks that it starts.
	current = local(0)
	start : #Kept = #Kept(next = 1, running = maps.empty(), names = maps.empty(), ended = #Nil(), measured = #Nil())
	cell(start, (kept : () -> #Kept, _ : (#Kept) -> (), change : ((#Kept) -> #Kept) -> #Kept) {
		here = () -> Int { value_of(current) |> (number : Int) { number } & (_) { 0 } }
		measure = (entry : Measurement) {
			_ = change((all : #Kept) -> #Kept { #Kept(..all, measured = #Cons(entry, all.measured)) })
			()
		}
		finish = (number : Int, failed : Bool) {
			_ = change((all : #Kept) -> #Kept {
				maps.get(all.running, number)
				|> (#Some((name, parent, attributes))) {
					above = maps.get(all.names, parent) |> (#Some(found)) { found } & (#None()) { "" }
					ended = #Span(name = name, parent = above, failed = failed, attributes = attributes)
					#Kept(..all, running = maps.remove(all.running, number), ended = #Cons(ended, all.ended))
				}
				 & (#None()) { all }
			})
			()
		}
		value = body() <- (#Telemetry(
			span = [B, M](name : String, inner : () <- (..M) -> B, .. = attributes : Data) -> B {
				parent = here()
				number = change((all : #Kept) -> #Kept {
					running = maps.insert(all.running, all.next, (name = name, parent = parent, attributes = attributes))
					#Kept(..all, next = all.next + 1, running = running, names = maps.insert(all.names, all.next, name))
				}).next - 1
				cell(#True(), (failed : () -> Bool, mark : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) -> B {
					ensure(
						() -> B {
							result = during(current, number, inner)
							mark(#False())
							result
						},
						() { finish(number, failed()) },
					)
				})
			},
			annotate = (.. = attributes : Data) {
				number = here()
				_ = change((all : #Kept) -> #Kept {
					maps.get(all.running, number)
					|> (#Some(span)) {
						more = (name = span.name, parent = span.parent, attributes = (..span.attributes, ..attributes))
						#Kept(..all, running = maps.insert(all.running, number, more))
					}
					 & (#None()) { all }
				})
				()
			},
			count  = (name : String, amount : Int, .. = attributes : Data) { measure((name, amount, ..attributes)) },
			record = (name : String, value : Float, .. = attributes : Data) { measure((name, value, ..attributes)) },
			gauge  = (name : String, value : Float, .. = attributes : Data) { measure((name, value, ..attributes)) },
		))
		last = kept()
		(value = value, spans = arrays.reverse(to_array(last.ended)), measurements = arrays.reverse(to_array(last.measured)))
	})
}
--- csharp pure
using System;
using System.Threading.Tasks;
using I.Runtime;

public static object Local(object value) => new Ambient(value);

public static object ValueOf(object local) => ((Ambient)local).Value;

public static ValueTask<R> During<R>(object local, object value, Func<ValueTask<R>> body) =>
    ((Ambient)local).During(value, body);
