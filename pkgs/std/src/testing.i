// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Tests. A test is a function that a module whose name ends with '_test' exports, and 'i test' runs all of them:
//
//     (
//         (total) = shop/prices,
//     )
//
//     (
//         an_empty_cart_is_free,
//         discounts,
//     )
//
//     an_empty_cart_is_free = () { testing.equal(total(arrays.of()), 0) }
//
//     discounts = () {
//         testing.each(arrays.of((10, 100), (20, 190), (50, 450)), ((count, price)) {
//             testing.equal(total(arrays.init(count, (_ : Int) { 10 })), price)
//         })
//     }
//
// A test that returns has passed. It fails when it raises a failure, as the assertions here do, or when it panics. The
// others run in either case, all at the same time.
//
// A test says what it needs, as every function does, and gets a world of its own: a virtual clock that starts with the
// year 2000, numbers that are the same in every run, no files, and a console whose output is shown only if the test
// fails. 'real' reaches the real world.

(
	std/collections/arrays,
	(#Cons, #Nil, List, to_array) = std/collections/lists,
	(#Map) = std/collections/maps,
	std/collections/sets,
	std/concurrency/queues,
	std/concurrency/scopes,
	(cell) = std/concurrency/states,
	std/concurrency/tasks,
	(if, show, to_int) = std/core,
	std/data/json,
	std/data/math,
	std/data/samples,
	(#Schema) = std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Network) = std/host,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	(#Commands) = std/system/commands,
	(#Console, print) = std/system/console,
	(#Files) = std/system/files,
	(#Log) = std/system/log,
	std/system/paths,
	(#Process) = std/system/process,
	(#Random) = std/system/random,
	telemetry = (#Telemetry) = std/system/telemetry,
	std/system/time,
	std/testing/cache,
	std/testing/coverage,
)

(
	equal,
	not_equal,
	contains,
	check,
	fail,
	raises,
	panics,
	#Test,
	step,
	each,
	property,
	snapshot,
	benchmark,
	skip,
	real,
	#Case,
	case,
	main,
)

// How a test has ended.
End = #Passed | #Skipped | #Failed

#Passed = ()
#Skipped = (message = String)
// It tells the places in the source at which the test was.
#Failed = (message = String, places = () -> Array[String])

--- csharp pure
using System;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.Diagnostics;
using System.Linq;
using System.Runtime.ExceptionServices;
using System.Threading.Tasks;
using I.Runtime;

private sealed class Ended(object tag, object value, bool skips)
    : FailureException("A test raised a failure after it had ended.")
{
    public readonly object Tag = tag;
    public readonly object Value = value;
    public readonly bool Skips = skips;
}

// Runs a test as a task, because a panic cancels the task in which it happens, and tells how it has ended. 'body'
// receives what raises a failure and what skips the test. The result is 'None' if the test does not end within 'limit'
// milliseconds, where 0 is no limit.
public static async ValueTask<Option<End>> Attempt<E, A, B>(
    long limit, Func<Func<E, A>, Func<string, B>, ValueTask> body, [Need] Foreign foreign)
{
    var tag = new object();
    var fiber = new Fiber(async () => await body(
        value => throw new Ended(tag, value, false),
        message => throw new Ended(tag, message, true)));
    Exception error;
    using (Fiber.Cancellation.Register(fiber.Cancel))
    {
        fiber.Start();
        var ending = fiber.Ended;
        if (limit > 0 && await Task.WhenAny(ending, Task.Delay(TimeSpan.FromMilliseconds(limit))) != ending)
        {
            fiber.Cancel();
            // A function of .NET that does not return cannot be cancelled. The other tests do not wait for it.
            await Task.WhenAny(ending, Task.Delay(5000));
            return new None();
        }
        error = await Settled(ending);
    }
    if (error == null) return new Some<End>(new Passed());
    // Finding the places takes longer than most tests, so it is left to the report.
    ImmutableArray<string> Places()
    {
        var places = Runtime.Places(error);
        // Who calls the test does not matter.
        var outermost = Array.FindLastIndex(places, place => place.Contains("_test.i(", StringComparison.Ordinal));
        return [.. outermost < 0 ? places : places[..(outermost + 1)]];
    }
    if (error is Ended ended && ReferenceEquals(ended.Tag, tag))
        return new Some<End>(ended.Skips
            ? new Skipped((string)ended.Value)
            : new Failed(ended.Value as string ?? Runtime.Show(ended.Value), Places));
    if (!Runtime.IsPanic(error)) ExceptionDispatchInfo.Throw(error);
    return new Some<End>(new Failed(Runtime.Message(error), Places));
}

// Runs 'body' apart from the tasks that the clock of the test waits for.
public static async ValueTask<R> Outside<R>(Func<ValueTask<R>> body)
{
    R result = default;
    await Bubble.Leave(async () => result = await body());
    return result;
}

// The lines in which two texts differ, after '-' if only the first has them and after '+' if only the second has them,
// with up to three lines around them. '...' stands for others.
public static string Difference(string expected, string actual)
{
    var (a, b) = (expected.Split('\n'), actual.Split('\n'));
    var shorter = Math.Min(a.Length, b.Length);
    var start = 0;
    while (start < shorter && a[start] == b[start]) start++;
    var end = 0;
    while (end < shorter - start && a[^(end + 1)] == b[^(end + 1)]) end++;
    var (n, m) = (a.Length - start - end, b.Length - start - end);
    // How many lines what follows these two has in common. Texts that are too long for that count as different.
    var compared = (long)n * m <= 4_000_000;
    var common = compared ? new int[n + 1, m + 1] : new int[1, 1];
    if (compared)
        for (var i = n - 1; i >= 0; i--)
            for (var j = m - 1; j >= 0; j--)
                common[i, j] = a[start + i] == b[start + j]
                    ? common[i + 1, j + 1] + 1
                    : Math.Max(common[i + 1, j], common[i, j + 1]);
    var lines = new List<string>();
    foreach (var line in a.Take(start)) lines.Add("  " + line);
    for (int i = 0, j = 0; i < n || j < m;)
        if (compared && i < n && j < m && a[start + i] == b[start + j])
        {
            lines.Add("  " + a[start + i]);
            i++;
            j++;
        }
        else if (i < n && (j == m || !compared || common[i + 1, j] >= common[i, j + 1])) lines.Add("- " + a[start + i++]);
        else lines.Add("+ " + b[start + j++]);
    foreach (var line in a.Skip(a.Length - end)) lines.Add("  " + line);
    var shown = new bool[lines.Count];
    for (var i = 0; i < lines.Count; i++)
        if (lines[i][0] != ' ')
            for (var j = Math.Max(0, i - 3); j <= Math.Min(lines.Count - 1, i + 3); j++) shown[j] = true;
    var result = new List<string>();
    for (var i = 0; i < lines.Count; i++)
        if (shown[i]) result.Add(lines[i].TrimEnd());
        else if (i == 0 || shown[i - 1]) result.Add("...");
    return string.Join("\n", result);
}

// Calls 'body' again and again. The result is how long one call takes, in nanoseconds: the median, the least, and the
// most of up to 10 rounds, and then how many bytes one call allocates.
public static async ValueTask<double[]> Measure<A>(Func<ValueTask<A>> body, [Need] Foreign foreign)
{
    // A round takes about 0.1 s, so that the clock is precise enough. The rounds before the first that counts let .NET
    // optimize the code.
    const double Round = 1e8;
    var start = Stopwatch.GetTimestamp();
    var calls = 1L;
    for (var time = await Rounded(body, 1); time < Round || Stopwatch.GetElapsedTime(start).TotalSeconds < 0.5;)
    {
        // As Go does: a little more than is expected to be enough, but the first rounds say little.
        if (time < Round) calls = Math.Clamp((long)(1.2 * calls * Round / Math.Max(time, 1)), calls + 1, 100 * calls);
        time = await Rounded(body, calls);
    }
    GC.Collect();
    var times = new List<double>();
    var bytes = GC.GetTotalAllocatedBytes(true);
    start = Stopwatch.GetTimestamp();
    while (times.Count < 10 && (times.Count < 3 || Stopwatch.GetElapsedTime(start).TotalSeconds < 5))
        times.Add(await Rounded(body, calls) / calls);
    var allocated = (double)(GC.GetTotalAllocatedBytes(true) - bytes) / (times.Count * calls);
    times.Sort();
    return [(times[(times.Count - 1) / 2] + times[times.Count / 2]) / 2, times[0], times[^1], Math.Round(allocated)];
}

private static async ValueTask<double> Rounded<A>(Func<ValueTask<A>> body, long calls)
{
    var start = Stopwatch.GetTimestamp();
    for (var i = 0L; i < calls; i++) await body();
    return Stopwatch.GetElapsedTime(start).TotalNanoseconds;
}

// Whether the choices 'first' are simpler than 'second': fewer, or as many of which the first that differs is less.
public static bool Simpler(long[] first, long[] second) =>
    first.Length < second.Length || first.Length == second.Length && first.AsSpan().SequenceCompareTo(second) < 0;

// What a panic of 'body' says, if there is one. 'body' runs as a task for the same reason as a test does.
public static async ValueTask<Option<string>> Panicking(Func<ValueTask> body)
{
    var fiber = new Fiber(async () => await body());
    Exception error;
    using (Fiber.Cancellation.Register(fiber.Cancel))
    {
        fiber.Start();
        error = await Settled(fiber.Ended);
    }
    if (error == null) return new None();
    if (!Runtime.IsPanic(error)) ExceptionDispatchInfo.Throw(error);
    return new Some<string>(Runtime.Message(error));
}

// The error with which a task has ended, or null. Who cancels it does not want to know, so that is passed on.
private static async Task<Exception> Settled(Task ending)
{
    await Bubble.Idle(Bubble.Current, ending).ConfigureAwait(
        ConfigureAwaitOptions.ContinueOnCapturedContext | ConfigureAwaitOptions.SuppressThrowing);
    if (ending.IsCanceled) await ending;
    return ending.Exception?.InnerException;
}

--- i
// The two values are equal by '=='.
equal = (actual : Any, expected : Data) <- (_ : #Fail[String]) -> () {
	actual == expected |> (#True()) { () } & (#False()) {
		raise("Expected " <> show(expected) <> ", but got " <> show(actual) <> ".")
	}
}

not_equal = (actual : Any, unwanted : Data) <- (_ : #Fail[String]) -> () {
	actual != unwanted |> (#True()) { () } & (#False()) { raise("Did not expect " <> show(actual) <> ".") }
}

// contains checks that the text has the part in it.
contains = (text : String, part : String) <- (_ : #Fail[String]) -> () {
	@if(strings.contains(text, part), (), raise("Expected " <> show(text) <> " to contain " <> show(part) <> "."))
}

// The condition is true.
check = (condition : Bool, message : String) <- (_ : #Fail[String]) -> () {
	condition |> (#True()) { () } & (#False()) { raise(message) }
}

// Ends the test, which has failed.
fail = (message : String) <- (_ : #Fail[String]) -> Never { raise(message) }

// 'body' raises a failure. The result is what it raised.
raises = [A, E, N](body : () <- (..N, #Fail[E]) -> A) <- (_ : #Fail[String]) -> E {
	catch(body) |> (#Error(error)) { error } & (#Ok(value)) {
		raise("Expected a failure, but got " <> show(value) <> ".")
	}
}

// 'body' panics. The result is the message. Only a test can go on after a panic.
panics = [A, N](body : () <- (..N) -> A) <- (_ : #Test, _ : #Fail[String]) -> String {
	message = panicking(() {
		_ = body()
		()
	})
	message |> (#Some(text)) { text } & (#None()) { raise("Expected a panic.") }
}

// The test or the step that runs, which 'panics', 'step', 'each', 'skip', and 'real' need.
#Test = (
	name   = String,
	begin  = (String) -> (Outcome) -> (),
	failed = () -> (),
	skip   = (String) -> Never,
	world  = World,
)

// The services of the real world.
World = (
	console   = #Console,
	files     = #Files,
	clock     = #Clock,
	random    = #Random,
	process   = #Process,
	commands  = #Commands,
	log       = #Log,
	telemetry = #Telemetry,
	network   = #Network,
	foreign   = #Foreign,
	// Where the random numbers of every test start.
	seed = Int,
	// Whether the tests run to be measured.
	measures = Bool,
	// Whether to write the snapshots of the project.
	update = Bool,
)

#Running = ()
// What a benchmark has found, for one call: nanoseconds and bytes.
#Measured = (median = Float, least = Float, most = Float, bytes = Float)

// It has passed in an earlier run, and nothing that it depends on has changed since.
#Cached = ()

Outcome = End | #Measured | #Cached

// How a test or a step has ended, and how long it took.
Result = (name = String, outcome = Outcome, milliseconds = Int)

// A test and its steps, by the order in which they have started. While one runs, 'milliseconds' is when it started.
Progress = #Map[Int, (name = String, outcome = #Running | Outcome, milliseconds = Int)]

// Runs a part of a test, which has a name of its own and can fail while the parts after it still run. The test has then
// failed as well. What the parts share, the test makes before them and releases after them:
//
//     lending = () {
//         sqlite.memory(() {
//             prepare()
//             testing.step("a book is lent", () { ... })
//             testing.step("and given back", () { ... })
//         })
//     }
step = [E, N](name : String, body : () <- (..N, #Test, #Fail[E]) -> ()) <- (test : #Test) -> () {
	full = test.name <> "/" <> name
	observed(full, test.world, test.begin, time.milliseconds(0), body)
	|> (#Failed(..)) { test.failed() }
	 & (_) { () }
}

// Runs a step for each row of a table. The row is its name.
each = [A, E, N](rows : Array[A], body : (A) <- (..N, #Test, #Fail[E]) -> ()) <- (_ : #Test) -> () {
	arrays.each(rows, (row : A) { step(show(row), () { body(row) }) })
}

// Runs 'body' with 'runs' values that the schema accepts, small ones first, to find one for which it fails:
//
//     nothing_is_lost = () {
//         testing.property(schemas.array(schemas.int), (xs) {
//             testing.equal(arrays.reverse(arrays.reverse(xs)), xs)
//         })
//     }
//
// The test then fails with the simplest such value that is found, which its output shows. The values are the same in
// every run, unless 'i test --seed' asks for others. 'body' can make further choices with '#Random', which are made simpler as well. A value that 'body' skips
// does not count, and the test is skipped if there is no other.
property = [A, E, N](
	schema : #Schema[A],
	body   : (A) <- (..N, #Console, #Random, #Test, #Fail[E]) -> (),
	runs   : Int = 100,
) <- (test : #Test, random : #Random, _ : #Fail[E | String]) -> () {
	silent = #Console(write = (_) { () }, write_error = (_) { () }, read_line = () { #None() }, read_all = () { "" })
	// 'choose' makes the source of the choices, with a function that gives the value up.
	try = (size : Int, choose : ((String) -> Never) -> #Random) -> Trial {
		recorded((keep : (#Random) -> #Random, seen : (String) -> ()) -> End {
			observed(test.name, test.world, quietly, time.milliseconds(0), () <- (own : #Test) {
				random = keep(choose(own.skip))
				value = samples.of(schema, size) <- (random)
				seen(show(value))
				body(value) <- (silent, random)
			})
		})
	}
	search = (run : Int, passed : Int, message : String) -> () {
		size = run * 20 / runs
		run == runs
		|> (#True()) { passed == 0 |> (#True()) { test.skip(message) } & (#False()) { () } }
		 & (#False()) {
			tried = try(size, (_ : (String) -> Never) { random })
			(tried.outcome, tried.value)
			|> ((#Passed(), _)) { search(run + 1, passed + 1, message) }
			 & ((#Skipped(message), _)) { search(run + 1, passed, message) }
			 & ((#Failed(message, ..), #None())) { panic(message) }
			 & ((#Failed(message, ..), #Some(_))) {
				least = simplest(tried, (choices) { try(size, (skip : (String) -> Never) { replayed(choices, skip) }) })
				choices = replayed(least.choices, test.skip)
				value = samples.of(schema, size) <- (choices)
				print("With " <> show(value))
				body(value) <- (choices)
				// What depends on time or on the order of tasks can pass now.
				raise("It failed for this value, but not when it was repeated: " <> message)
			 }
		 }
	}
	search(0, 0, "'runs' is 0.")
}

// A run of a property: the choices that were made, the value that came of them, if one did, and how it ended.
Trial = (choices = Array[Int], value = Option[String], outcome = End)

// Runs 'body' with a function that makes a source remember its choices, and one that remembers the value.
recorded = [N](body : ((#Random) -> #Random, (String) -> ()) <- (..N) -> End) -> Trial {
	none : (made = List[Int], value = Option[String]) = (made = #Nil(), value = #None())
	cell(none, (get : () -> (made = List[Int], value = Option[String]), _, update) {
		keep = (source : #Random) -> #Random {
			#Random(below = (bound : Int) -> Int {
				choice = source.below(bound)
				_ = update((before) { (made = #Cons(choice, before.made), value = before.value) })
				choice
			})
		}
		outcome = body(keep, (value : String) {
			_ = update((before) { (made = before.made, value = #Some(value)) })
			()
		})
		(choices = arrays.reverse(to_array(get().made)), value = get().value, outcome = outcome)
	})
}

// Makes these choices, as far as they are possible, and then the simplest ones. What wants many more of those would
// want them without end, such as a value that a check accepts, and is given up.
replayed = (choices : Array[Int], skip : (String) -> Never) -> #Random {
	rest = queues.unbounded[Int]()
	arrays.each(arrays.append(choices, arrays.repeat(0, 100)), rest.offer)
	rest.close()
	#Random(below = (bound : Int) -> Int {
		rest.take()
		|> (#Some(choice)) { bound > 0 && { choice >= bound || choice < 0 } |> (#True()) { bound - 1 } & (#False()) { choice } }
		 & (#None()) { skip("There are no more choices.") }
	})
}

// The simplest failure that is reached by leaving choices out and by making them less, one step after another. It stops
// after 2,000 runs or 20 seconds.
simplest = [N](first : Trial, try : (Array[Int]) <- (..N) -> Trial) <- (test : #Test) -> Trial {
	start = test.world.clock.ticks()
	cell((best = first, tried = 0), (search : () -> (best = Trial, tried = Int), _, update) {
		choices = () { search().best.choices }
		ended = () { search().tried >= 2000 || test.world.clock.ticks() - start > 20000 }
		// Whether these choices also fail, and are simpler, so that the search goes on from them.
		better = (changed : Array[Int]) -> Bool {
			next = try(changed)
			fails = (next.outcome, next.value) |> ((#Failed(..), #Some(_))) { #True() } & (_) { #False() }
			found = fails && simpler(next.choices, choices())
			_ = update((before) { (best = @if(found, next, before.best), tried = before.tried + 1) })
			found
		}
		// From the end to the start, because what comes later depends on what comes before.
		left_out = (width : Int, from : Int) -> () {
			now = choices()
			narrower = @if(width > 8, width / 2, width - 1)
			width == 0 || ended()
			|> (#True()) { () }
			 & (#False()) {
				from < 0
				|> (#True()) { left_out(narrower, arrays.length(now) - narrower) }
				 & (#False()) {
					_ = better(arrays.append(arrays.take(now, from), arrays.skip(now, from + width)))
					left_out(width, math.min(from, arrays.length(choices())) - @if(width > 8, width / 2, 1))
				 }
			 }
		}
		// Between a choice that does not fail, as far as is known, and the one that does.
		halved = (index : Int, low : Int) -> () {
			now = choices()
			high = arrays.get(now, index) |> (#Some(choice)) { choice } & (#None()) { 0 }
			high - low <= 1 || ended()
			|> (#True()) { () }
			 & (#False()) {
				middle = low + { high - low } / 2
				less = arrays.set(now, index, middle)
				// The next choice is often one below a limit that this one sets, so it also tries the greatest.
				lower = better(less) || { index + 1 < arrays.length(now) && better(arrays.set(less, index + 1, math.max_int)) }
				halved(index, @if(lower, low, middle))
			 }
		}
		made_less = (index : Int) -> () {
			now = choices()
			index >= arrays.length(now) || ended()
			|> (#True()) { () }
			 & (#False()) {
				arrays.at(now, index) <= 0 || better(arrays.set(now, index, 0)) |> (#True()) { () } & (#False()) { halved(index, 0) }
				made_less(index + 1)
			 }
		}
		onward = () -> () {
			before = choices()
			left_out(arrays.length(before), 0)
			made_less(0)
			choices() == before || ended() |> (#True()) { () } & (#False()) { onward() }
		}
		onward()
		search().best
	})
}

// Compares the text with the file of this name in the directory 'snapshots' of the project, for a text that is easier to
// review than to write, such as a document or generated code:
//
//     testing.snapshot(json.stringify(document, indent = "\t") <> "\n", "openapi.json")
//
// 'i test --update' writes the files whose text is another one now, or that are not there. Review what has changed.
snapshot = (actual : String, name : String) <- (test : #Test, _ : #Fail[String]) -> () {
	path = paths.join("snapshots", name)
	kept = real(() <- (files : #Files) { catch(() { files.read(path) }) })
	text = kept |> (#Ok(found)) { strings.replace(found, "\r\n", "\n") } & (#Error(_)) { "" }
	(kept, text == actual, test.world.update)
	|> ((#Ok(_), #True(), _)) { () }
	 & ((_, _, #True())) {
		written = real(() <- (files : #Files) {
			catch(() {
				files.create_directory(paths.directory(path))
				files.write(path, actual)
			})
		})
		written
		|> (#Ok(_)) { test.world.console.write_error("wrote " <> path <> "\n") }
		 & (#Error(what)) { raise("The snapshot '" <> name <> "' cannot be written: " <> show(what)) }
	 }
	 & ((#Error(files.#NotFound(..)), _, _)) { raise("There is no snapshot '" <> name <> "'. 'i test --update' writes it.") }
	 & ((#Error(what), _, _)) { raise("The snapshot '" <> name <> "' cannot be read: " <> show(what)) }
	 & (_) { raise("The text is not that of the snapshot '" <> name <> "':\n" <> difference(text, actual)) }
}

// A step that measures how long 'body' takes, and how many bytes it allocates:
//
//     sorting = () {
//         numbers = random.shuffle(arrays.range(0, 1000))
//         testing.benchmark("1000 numbers", () { arrays.sort(numbers) })
//     }
//
// It does so for 'i test --bench', which runs one test at a time, as a release build. Other runs call 'body' once, so
// that it stays correct. What 'body' returns is not used. Calling a function takes a few nanoseconds of its own.
benchmark = [A, E, N](name : String, body : () <- (..N, #Test, #Fail[E]) -> A) <- (test : #Test) -> () {
	full = test.name <> "/" <> name
	finish = test.begin(full)
	cell(arrays.of[Float](), (found : () -> Array[Float], keep, _) {
		outcome = observed(full, test.world, quietly, time.milliseconds(0), () {
			test.world.measures
			|> (#True()) { keep(measure(body) <- (test.world.foreign)) }
			 & (#False()) {
				_ = body()
				()
			 }
		})
		at = (index : Int) { arrays.at(found(), index) }
		measured = outcome == #Passed() && test.world.measures
		finish(
			measured
			|> (#True()) { #Measured(median = at(0), least = at(1), most = at(2), bytes = at(3)) }
			 & (#False()) { outcome },
		)
		outcome |> (#Failed(..)) { test.failed() } & (_) { () }
	})
}

// A step that no report shows.
quietly = (_ : String) -> (Outcome) -> () { (_) { () } }

// Ends the test, which has neither passed nor failed, such as one that this computer cannot run.
skip = (message : String) <- (test : #Test) -> Never { test.skip(message) }

// Runs 'body' with the real world instead of that of the test, such as to reach a server. A service that the test has
// named is still that of the test, so 'body' names those that it uses itself:
//
//     now = testing.real(() <- (clock : #Clock) { clock.now() })
real = [A, N](
	body : () <- (..N, #Console, #Files, #Clock, #Random, #Process, #Commands, #Log, #Telemetry, #Network) -> A,
) <- (test : #Test) -> A {
	world = test.world
	outside(() {
		body() <- (world.console, world.files, world.clock, world.random, world.process, world.commands, world.log, world.telemetry, world.network)
	})
}

// Runs a test or a step within a limit, if that is not 0, and tells 'begin' how it ends.
observed = [E, N](
	name  : String,
	world : World,
	begin : (String) -> (Outcome) -> (),
	limit : time.#Duration,
	body  : () <- (..N, #Test, #Fail[E]) -> (),
) -> End {
	cell(0, (steps : () -> Int, _ : (Int) -> (), update : ((Int) -> Int) -> Int) {
		failed = () {
			_ = update((before : Int) { before + 1 })
			()
		}
		finish = begin(name)
		end = attempt(limit.milliseconds, (exit : (E) -> Never, skip : (String) -> Never) {
			test = #Test(name = name, begin = begin, failed = failed, skip = skip, world = world)
			body() <- (test, #Fail(raise = exit))
		}) <- (world.foreign)
		outcome = end
			|> (#Some(#Passed())) { in_steps(steps()) }
			 & (#Some(found)) { found }
			 & (#None()) { too_long(limit) }
		finish(outcome)
		outcome
	})
}

// How a test has ended whose own body returned.
in_steps = (failed : Int) -> End {
	failed
	|> (0) { #Passed() }
	 & (1) { failure("One of its steps failed.") }
	 & (_) { failure(show(failed) <> " of its steps failed.") }
}

too_long = (limit : time.#Duration) -> End { failure("It did not end within " <> time.describe(limit) <> ".") }

// A failure that no place in the source has caused.
failure = (message : String) -> End { #Failed(message = message, places = () -> Array[String] { arrays.of() }) }

// A test with its name, for 'main'. 'code' identifies what it runs. It is empty if nobody can tell what the test reads, so
// that its result says nothing about the next run.
#Case = (name = String, code = String, run = (World, time.#Duration) -> Report)

Report = (results = Array[Result], output = String)

// Makes a test of a function, and of what a test provides. 'i test' runs a program that calls it for each test.
case = [E](
	name : String,
	code : String,
	body : () <- (#Console, #Files, #Clock, #Random, #Process, #Log, #Telemetry, #Foreign, scopes.#Scope, #Test, #Fail[E]) -> (),
) -> #Case {
	#Case(name = name, code = code, run = (world : World, limit : time.#Duration) -> Report {
		kept((console : #Console) -> Array[Result] {
			cell(maps.empty(), (get : () -> Progress, _ : (Progress) -> (), update : ((Progress) -> Progress) -> Progress) {
				now = world.clock.ticks
				begin = (name : String) -> (Outcome) -> () {
					start = now()
					waiting = (name = name, outcome = #Running(), milliseconds = start)
					// The number of the results before it, which no other step gets.
					number = maps.size(update((all : Progress) -> Progress { maps.insert(all, maps.size(all), waiting) })) - 1
					(outcome : Outcome) {
						ended = (name = name, outcome = outcome, milliseconds = now() - start)
						_ = update((all : Progress) -> Progress { maps.insert(all, number, ended) })
						()
					}
				}
				_ = observed(name, world, begin, limit, () { alone(console, body) })
				end = now()
				arrays.map(maps.values(get()), (last) -> Result {
					last.outcome
					|> (#Running()) { (name = last.name, outcome = too_long(limit), milliseconds = end - last.milliseconds) }
					 & (outcome) { (name = last.name, outcome = outcome, milliseconds = last.milliseconds) }
				})
			})
		})
	})
}

// Runs 'body' with a console that keeps what is written, errors as well, in the order in which it is written.
kept = [A, N](body : (#Console) <- (..N) -> A) -> (results = A, output = String) {
	cell(#Nil(), (get : () -> List[String], _ : (List[String]) -> (), update : ((List[String]) -> List[String]) -> List[String]) {
		add = (text : String) {
			_ = update((before : List[String]) -> List[String] { #Cons(text, before) })
			()
		}
		results = body(#Console(
			write       = add,
			write_error = add,
			read_line   = () -> Option[String] { #None() },
			read_all    = () -> String { "" },
		))
		(results = results, output = strings.join(arrays.reverse(to_array(get())), ""))
	})
}

// Runs a test in a world of its own.
alone = [E](
	console : #Console,
	body    : () <- (#Console, #Files, #Clock, #Random, #Process, #Log, #Telemetry, #Foreign, scopes.#Scope, #Test, #Fail[E]) -> (),
) <- (test : #Test, _ : #Fail[E]) -> () {
	messages = log.to(console.write_error)
	// The year 2000.
	clock.virtual(946684800000, () {
		random.seeded(test.world.seed, () {
			process.fixed(arrays.of(), arrays.of(), () {
				_ = files.memory(arrays.of(), () {
					telemetry.silent(() { scopes.run(() { body() <- (console, messages, test.world.foreign) }) })
				})
				()
			})
		})
	})
}

// 'cached' tells how many of those that passed did so in an earlier run.
Totals = (passed = Int, cached = Int, failed = Int, skipped = Int)

// Runs the tests and reports them in their order. The status is 1 if one has failed.
//
// The program starts in the directory of the project. '--filter=text' runs only the tests whose name contains the text,
// '--timeout=seconds' limits the time of each, '--seed=number' gives the tests other random numbers, '--update' writes
// the snapshots, '--bench' measures the benchmarks, '--coverage' reports the statements that no test has reached,
// '--verbose' also reports the tests that pass, and '--json' reports each as a line of JSON. '--results=path' names the
// file that keeps the tests that have passed. They do not run again until something changes on which they depend, or
// '--fresh' is given.
main = (cases : Array[#Case]) <- (
	console   : #Console,
	files     : #Files,
	clock     : #Clock,
	random    : #Random,
	process   : #Process,
	commands  : #Commands,
	log       : #Log,
	telemetry : #Telemetry,
	network   : #Network,
	foreign   : #Foreign,
) -> Int {
	arguments = process.arguments()
	measures = arrays.contains(arguments, "--bench")
	number = (name : String, usual : Int) { option(arguments, name) |> options.flat_map(strings.parse_int) |> options.default_value(usual) }
	world = (
		console   = console,
		files     = files,
		clock     = clock,
		random    = random,
		process   = process,
		commands  = commands,
		log       = log,
		telemetry = telemetry,
		network   = network,
		foreign   = foreign,
		seed      = number("--seed=", 0),
		update    = arrays.contains(arguments, "--update"),
		measures  = measures,
	)
	filter = option(arguments, "--filter=") |> options.default_value("")
	report = arrays.contains(arguments, "--json")
		|> (#True()) { as_json }
		 & (#False()) {
			verbose = arrays.contains(arguments, "--verbose")
			(result : Result, output : String) -> String { as_text(result, output, verbose) }
		 }
	chosen = arrays.filter(cases, (one : #Case) { strings.contains(one.name, filter) })
	start = clock.ticks()
	@if(arrays.is_empty(chosen), console.write_error("No test has a name that contains '" <> filter <> "'.\n"), ())
	place = option(arguments, "--results=")
	before = place |> options.map(cache.load) |> options.default_value(maps.empty())
	usable = @if(arrays.contains(arguments, "--fresh"), maps.empty(), before)
	(totals, passed) = all(chosen, world, time.seconds(number("--timeout=", @if(measures, 0, 60))), report, options.is_some(place), usable)
	place |> (#Some(path)) { keep(path, cases, chosen, before, passed) } & (#None()) { () }
	@if(arrays.contains(arguments, "--coverage"), report_coverage(arrays.contains(arguments, "--json")), ())
	print(summary(totals, clock.ticks() - start, arrays.contains(arguments, "--json")))
	@if(totals.failed > 0, 1, 0)
}

// Keeps the tests that have passed, and those that have not run this time.
keep = (
	path   : String,
	cases  : Array[#Case],
	chosen : Array[#Case],
	before : #Map[String, cache.Kept],
	passed : Array[(String, cache.Kept)],
) <- (console : #Console, _ : #Files) -> () {
	names = (some : Array[#Case]) { sets.from_array(arrays.map(some, (one) { one.name })) }
	left = sets.difference(names(cases), names(chosen))
	kept = arrays.filter(maps.to_array(before), ((name, _)) { sets.contains(left, name) })
	after = maps.from_array(arrays.append(kept, passed))
	@if(after == before, (), {
		catch(() { cache.store(path, after) })
		|> (#Ok(_)) { () }
		 & (#Error(what)) { console.write_error("'" <> path <> "' cannot be written: " <> show(what) <> "\n") }
	})
}

// Reports what the tests have not reached, and writes it for other programs.
report_coverage = (as_json : Bool) <- (console : #Console, files : #Files) -> () {
	covered = coverage.covered()
	console.write(@if(as_json, coverage.to_json(covered), coverage.to_text(covered)))
	path = paths.join("obj", "test", "coverage.lcov")
	catch(() { files.write(path, coverage.to_lcov(covered)) })
	|> (#Ok(_)) { () }
	 & (#Error(what)) { console.write_error("'" <> path <> "' cannot be written: " <> show(what) <> "\n") }
}

// Runs a test, or reports what 'known' says about it if that is still true. If the test has passed and its result is to
// be kept, the second value is what there is to keep.
once = (
	one   : #Case,
	world : World,
	limit : time.#Duration,
	keeps : Bool,
	known : #Map[String, cache.Kept],
) <- (files : #Files, process : #Process) -> (Report, Option[cache.Kept]) {
	code = one.code <> " " <> show(world.seed)
	is_usable = (kept : cache.Kept) {
		kept.code == code
			&& { limit.milliseconds == 0 || arrays.at(kept.steps, 0).milliseconds <= limit.milliseconds }
			&& cache.is_current(kept)
	}
	run = () -> (Report, Option[cache.Kept]) {
		(value = report, asked = asked) = cache.watched(world.console, files, process, world.commands, (console, files, process, commands) {
			one.run((..world, console = console, files = files, process = process, commands = commands), limit)
		})
		has_passed = arrays.all(report.results, (result) { result.outcome == #Passed() })
		steps = arrays.map(report.results, (result) { (name = result.name, milliseconds = result.milliseconds) })
		(report, @if(has_passed, #Some((code = code, steps = steps, asked = asked)), #None()))
	}
	keeps && one.code != ""
	|> (#False()) { (one.run(world, limit), #None()) }
	 & (#True()) {
		maps.get(known, one.name)
		|> (#Some(kept) ? is_usable(kept)) {
			again = arrays.map(kept.steps, (step) -> Result { (name = step.name, outcome = #Cached(), milliseconds = step.milliseconds) })
			((results = again, output = ""), #Some(kept))
		}
		 & (_) { run() }
	 }
}

// Runs several tests at a time, and reports each when those before it have been reported. The second value is what there
// is to keep.
all = (
	cases  : Array[#Case],
	world  : World,
	limit  : time.#Duration,
	report : (Result, String) -> String,
	keeps  : Bool,
	known  : #Map[String, cache.Kept],
) <- (_ : #Console, _ : #Files, _ : #Process) -> (Totals, Array[(String, cache.Kept)]) {
	ended = arrays.map(cases, (_ : #Case) { queues.unbounded[Report]() })
	(kept, totals) = tasks.both(
		() {
			tasks.map(arrays.range(0, arrays.length(cases)), (index : Int) {
				one = arrays.at(cases, index)
				(report, kept) = once(one, world, limit, keeps, known)
				arrays.at(ended, index).offer(report)
				kept |> options.map((kept) { (one.name, kept) })
			}, concurrency = @if(world.measures, 1, 16))
		},
		() {
			none = (passed = 0, cached = 0, failed = 0, skipped = 0)
			arrays.fold(ended, none, (before : Totals, next : queues.#Queue[Report]) -> Totals {
				next.take() |> (#Some(done)) { shown(done, before, report) } & (#None()) { before }
			})
		},
	)
	(totals, arrays.choose(kept, (one) { one }))
}

// Reports a test, with what it wrote, and then its steps.
shown = (done : Report, before : Totals, report : (Result, String) -> String) <- (console : #Console) -> Totals {
	arrays.fold(arrays.indexed(done.results), before, (before : Totals, (index : Int, result : Result)) -> Totals {
		console.write(report(result, @if(index == 0, done.output, "")))
		counted(before, result.outcome)
	})
}

counted = (before : Totals, outcome : Outcome) -> Totals {
	outcome
	|> (_ : #Passed | #Measured) { (..before, passed = before.passed + 1) }
	 & (#Cached()) { (..before, passed = before.passed + 1, cached = before.cached + 1) }
	 & (#Skipped(..)) { (..before, skipped = before.skipped + 1) }
	 & (#Failed(..)) { (..before, failed = before.failed + 1) }
}

option = (arguments : Array[String], name : String) -> Option[String] {
	arrays.find(arguments, (argument : String) { strings.starts_with(argument, name) })
	|> options.map((argument : String) -> String { strings.skip(argument, strings.length(name)) })
}

// Three digits of a number of nanoseconds, in the unit that fits.
in_unit = (nanoseconds : Float) -> String {
	(value, unit) = nanoseconds
		|> (_ ? nanoseconds < 1.0e3) { (nanoseconds, " ns") }
		 & (_ ? nanoseconds < 1.0e6) { (nanoseconds / 1.0e3, " µs") }
		 & (_ ? nanoseconds < 1.0e9) { (nanoseconds / 1.0e6, " ms") }
		 & (_) { (nanoseconds / 1.0e9, " s") }
	strings.format(value, @if(value < 10.0, 2, @if(value < 100.0, 1, 0))) <> unit
}

in_seconds = (milliseconds : Int) -> String { time.describe(time.milliseconds(milliseconds)) }

as_text = (result : Result, output : String, verbose : Bool) -> String {
	name = result.name <> " (" <> in_seconds(result.milliseconds) <> ")\n"
	result.outcome
	|> (#Passed()) { @if(verbose, "passed " <> name, "") }
	 & (#Cached()) { @if(verbose, "passed " <> result.name <> " (cached)\n", "") }
	 & (#Measured(median, least, most, bytes)) {
		range = " (" <> in_unit(least) <> " to " <> in_unit(most) <> ")"
		result.name <> ": " <> in_unit(median) <> range <> ", " <> show(to_int(bytes)) <> " bytes\n"
	 }
	 & (#Skipped(message)) { @if(verbose, "skipped " <> name <> indented(message, "    "), "") }
	 & (#Failed(message, places)) {
		at = arrays.map(places(), (place : String) -> String { "    at " <> place <> "\n" })
		written = @if(output == "", "", "    It wrote:\n" <> indented(output, "        "))
		"failed " <> name <> indented(message, "    ") <> strings.join(at, "") <> written
	 }
}

indented = (text : String, margin : String) -> String {
	lines = strings.split(strings.trim_end(text), "\n")
	strings.join(arrays.map(lines, (line : String) -> String { margin <> line <> "\n" }), "")
}

as_json = (result : Result, output : String) -> String {
	common = (outcome : String) {
		arrays.of(("test", result.name), ("outcome", outcome), ("milliseconds", result.milliseconds))
	}
	members = result.outcome
		|> (#Passed()) { common("passed") }
		 & (#Cached()) { arrays.append(common("passed"), arrays.of(("cached", #True()))) }
		 & (#Measured(median, least, most, bytes)) {
			numbers = arrays.of(("nanoseconds", median), ("least", least), ("most", most), ("bytes", bytes))
			arrays.append(common("passed"), numbers)
		 }
		 & (#Skipped(message)) { arrays.append(common("skipped"), arrays.of(("message", message))) }
		 & (#Failed(message, places)) {
			arrays.append(common("failed"), arrays.of(("message", message), ("places", places()), ("output", output)))
		 }
	json.stringify(json.object(..members)) <> "\n"
}

summary = (totals : Totals, milliseconds : Int, as_json : Bool) -> String {
	as_json |> (#True()) {
		json.stringify(json.object(
			passed       = totals.passed,
			cached       = totals.cached,
			failed       = totals.failed,
			skipped      = totals.skipped,
			milliseconds = milliseconds,
		))
	} & (#False()) {
		skipped = @if(totals.skipped == 0, "", ", " <> show(totals.skipped) <> " skipped")
		failed = @if(totals.failed == 0, "", ", " <> show(totals.failed) <> " failed")
		cached = @if(
			totals.cached == 0,
			"",
			@if(totals.cached == totals.passed, ", all cached", ", " <> show(totals.cached) <> " of them cached"),
		)
		show(totals.passed) <> " passed" <> cached <> failed <> skipped <> " (" <> in_seconds(milliseconds) <> ")"
	}
}
