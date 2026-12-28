// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Tests. A test is a function that a module whose name ends with '_test' exports, and 'i test' runs all of them:
//
//     (
//         shop/prices,
//     )
//
//     (
//         an_empty_cart_is_free,
//         larger_orders_get_a_discount,
//     )
//
//     an_empty_cart_is_free = () { testing.equal(prices.total(arrays.of()), 0) }
//
//     larger_orders_get_a_discount = () {
//         rows = arrays.of((count = 10, price = 100), (count = 20, price = 190), (count = 50, price = 450))
//         testing.each(rows, (row) { testing.equal(prices.total(arrays.repeat(10, row.count)), row.price) })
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
	(#Cons, #Nil, List) = std/collections/lists,
	(#Map) = std/collections/maps,
	std/collections/sets,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(compare, if, show, to_int) = std/core,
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
	std/system/commands,
	(#Console, print) = std/system/console,
	(#Files) = std/system/files,
	(#Log) = std/system/log,
	std/system/paths,
	(#Process) = std/system/process,
	(#Random) = std/system/random,
	(#Telemetry) = std/system/telemetry,
	std/system/time,
	std/testing/cache,
	std/testing/coverage,
)

(
	#Test,
	#Case,
	equal,
	not_equal,
	contains,
	check,
	fail,
	raises,
	panics,
	step,
	each,
	property,
	snapshot,
	benchmark,
	skip,
	real,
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
// milliseconds, if there is a limit.
public static async ValueTask<Option<End>> Attempt<E, A, B>(
    Option<long> limit, Func<Func<E, A>, Func<string, B>, ValueTask> body, [Need] Foreign foreign)
{
    var tag = new object();
    Unheard unheard = null;
    var fiber = new Fiber(async () =>
    {
        unheard = Unheard.Listen();
        await body(value => throw new Ended(tag, value, false), message => throw new Ended(tag, message, true));
    });
    Exception error;
    using (Fiber.Cancellation.Register(fiber.Cancel))
    {
        fiber.Start();
        var ending = fiber.Ended;
        if (limit is Some<long>(var milliseconds)
            && await Task.WhenAny(ending, Task.Delay(TimeSpan.FromMilliseconds(milliseconds))) != ending)
        {
            fiber.Cancel();
            // A function of .NET that does not return cannot be cancelled. The other tests do not wait for it.
            await Task.WhenAny(ending, Task.Delay(5000));
            return new None();
        }
        error = await Settled(ending);
    }
    if (error == null)
        return new Some<End>(unheard.Messages is { Length: > 0 } failures
            ? new Failed(
                string.Join("\n", failures.Select(found => $"A task failed, and nothing was waiting for it: {found}")),
                () => [])
            : new Passed());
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
// equal fails the test unless 'actual' equals 'expected' by '=='.
equal = (actual : Any, expected : Data) <- (_ : #Fail[String]) -> () {
	@if(actual == expected, (), raise("Expected " <> show(expected) <> ", but got " <> show(actual) <> "."))
}

// not_equal fails the test if 'actual' equals 'unwanted' by '=='.
not_equal = (actual : Any, unwanted : Data) <- (_ : #Fail[String]) -> () {
	@if(actual != unwanted, (), raise("Did not expect " <> show(actual) <> "."))
}

// contains fails the test unless 'part' is a part of 'text'.
contains = (text : String, part : String) <- (_ : #Fail[String]) -> () {
	@if(strings.contains(text, part), (), raise("Expected " <> show(text) <> " to contain " <> show(part) <> "."))
}

// check fails the test with 'message' unless 'condition' holds.
check = (condition : Bool, message : String) <- (_ : #Fail[String]) -> () { @if(condition, (), raise(message)) }

// fail ends the test, which has failed, with 'message'.
fail = (message : String) <- (_ : #Fail[String]) -> Never { raise(message) }

// raises fails the test unless 'body' raises a failure, and returns what it raised.
raises = [A, E, N](body : () <- (..N, #Fail[E]) -> A) <- (_ : #Fail[String]) -> E {
	catch(body)
	|> (#Ok(value)) { raise("Expected a failure, but got " <> show(value) <> ".") }
	 & (#Error(failure)) { failure }
}

// panics fails the test unless 'body' panics, and returns the message of the panic. Only a test can go on after a
// panic.
panics = [A, N](body : () <- (..N) -> A) <- (_ : #Test, _ : #Fail[String]) -> String {
	panicking(() {
		_ = body()
		()
	})
	|> (#Some(message)) { message }
	 & (#None()) { raise("Expected a panic.") }
}

// A #Test is the test or the step that runs, which 'panics', 'step', 'each', 'skip', and 'real' need.
#Test = (
	name         = String,
	begin        = (String) -> (Outcome) -> (),
	note_failure = () -> (),
	skip         = (String) -> Never,
	world        = World,
)

// The services of the real world.
World = (
	console   = #Console,
	files     = #Files,
	clock     = #Clock,
	random    = #Random,
	process   = #Process,
	commands  = commands.#Commands,
	log       = #Log,
	telemetry = #Telemetry,
	network   = #Network,
	foreign   = #Foreign,
	// Where the random numbers of every test start.
	seed = Int,
	// Whether the tests run to be measured.
	measures = Bool,
	// Whether the tests write the snapshots of the project.
	updates = Bool,
)

#Running = ()
// What a benchmark has found, for one call: nanoseconds and bytes.
#Measured = (median = Float, least = Float, most = Float, bytes = Float)

// It has passed in an earlier run, and nothing that it depends on has changed since.
#Cached = ()

Outcome = End | #Measured | #Cached

// How a test or a step has ended, and how long it took.
TestResult = (name = String, outcome = Outcome, milliseconds = Int)

// A test and its steps, by the order in which they have started. While one runs, 'milliseconds' is when it started.
Progress = #Map[Int, (name = String, outcome = #Running | Outcome, milliseconds = Int)]

// step runs 'body' as a part of the test, which has the name 'name' of its own and can fail while the parts after it
// still run. The test has then failed as well. What the parts share, the test makes before them and releases after
// them:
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
	observe(full, test.world, test.begin, #None(), body)
	|> (#Failed(..)) { test.note_failure() }
	 & (_) { () }
}

// each runs a step for each row of a table, in order. The name of a step is its row, as 'show' writes it.
each = [A, E, N](rows : Array[A], body : (A) <- (..N, #Test, #Fail[E]) -> ()) <- (_ : #Test) -> () {
	arrays.each(rows, (row) { step(show(row), () { body(row) }) })
}

// property runs 'body' with 'runs' values that the schema accepts, small ones first, to find one for which it fails:
//
//     nothing_is_lost = () {
//         testing.property(schemas.array(schemas.int), (xs) {
//             testing.equal(arrays.reverse(arrays.reverse(xs)), xs)
//         })
//     }
//
// The test then fails with the simplest such value that is found, which its output shows. The values are the same in
// every run, unless 'i test --seed' asks for others. 'body' can make further choices with '#Random', which are made
// simpler as well. A value that 'body' skips does not count, and the test is skipped if there is no other.
property = [A, E, N](
	schema : #Schema[A],
	body   : (A) <- (..N, #Console, #Random, #Test, #Fail[E]) -> (),
	runs   : Int = 100,
) <- (test : #Test, numbers : #Random, _ : #Fail[E | String]) -> () {
	// 'choose' makes the source of the choices, with a function that gives the value up.
	try = (size : Int, choose : ((String) -> Never) -> #Random) -> Trial {
		record_trial((remember, note_value) {
			observe(test.name, test.world, unreported, #None(), () <- (test : #Test) {
				numbers = remember(choose(test.skip))
				value = samples.of(schema, size) <- (numbers)
				note_value(show(value))
				console.silent(() { body(value) <- (numbers) })
			})
		})
	}
	search = (run : Int, passed : Int, message : String) -> () {
		size = run * 20 / runs
		@if(run == runs, @if(passed == 0, test.skip(message), ()), {
			trial = try(size, (_) { numbers })
			(trial.outcome, trial.value)
			|> ((#Passed(), _)) { search(run + 1, passed + 1, message) }
			 & ((#Skipped(message), _)) { search(run + 1, passed, message) }
			 & ((#Failed(message, ..), #None())) { panic(message) }
			 & ((#Failed(message, ..), #Some(_))) {
				least = shrink(trial, (choices) { try(size, (skip) { replayed(choices, skip) }) })
				numbers = replayed(least.choices, test.skip)
				value = samples.of(schema, size) <- (numbers)
				print("With " <> show(value))
				body(value) <- (numbers)
				// What depends on time or on the order of tasks can pass now.
				raise("It failed for this value, but not when it was repeated: " <> message)
			 }
		})
	}
	search(0, 0, "'runs' is 0.")
}

// A run of a property: the choices that were made, the value that came of them, if one did, and how it ended.
Trial = (choices = Array[Int], value = Option[String], outcome = End)

// Runs 'body' with a function that makes a source remember its choices, and one that notes the value.
record_trial = [N](body : ((#Random) -> #Random, (String) -> ()) <- (..N) -> End) -> Trial {
	nothing : (made = List[Int], value = Option[String]) = (made = #Nil(), value = #None())
	states.cell(nothing, (get, _, update) {
		remember = (source : #Random) {
			#Random(below = (bound) {
				choice = source.below(bound)
				_ = update((before) { (made = #Cons(choice, before.made), value = before.value) })
				choice
			})
		}
		outcome = body(remember, (value) {
			_ = update((before) { (made = before.made, value = #Some(value)) })
			()
		})
		(choices = arrays.reverse(lists.to_array(get().made)), value = get().value, outcome = outcome)
	})
}

// A source that makes these choices, as far as they are possible, and then the simplest ones. What wants many more of
// those would want them without end, such as a value that a check accepts, and is given up with 'skip'.
replayed = (choices : Array[Int], skip : (String) -> Never) -> #Random {
	rest = queues.unbounded[Int]()
	arrays.each(arrays.append(choices, arrays.repeat(0, 100)), rest.offer)
	rest.close()
	#Random(below = (bound) {
		rest.take()
		|> (#Some(choice)) { @if(bound > 0 && { choice >= bound || choice < 0 }, bound - 1, choice) }
		 & (#None()) { skip("There are no more choices.") }
	})
}

// The simplest failure that is reached from 'first' by leaving choices out and by making them less, one step after
// another. It stops after 2,000 runs or 20 seconds.
shrink = [N](first : Trial, try : (Array[Int]) <- (..N) -> Trial) <- (test : #Test) -> Trial {
	start = test.world.clock.ticks()
	states.cell((best = first, tried = 0), (get, _, update) {
		choices = () { get().best.choices }
		is_done = () { get().tried >= 2000 || test.world.clock.ticks() - start > 20000 }
		// Whether these choices also fail, and are simpler, so that the search goes on from them.
		improves = (changed : Array[Int]) -> Bool {
			next = try(changed)
			fails = (next.outcome, next.value) |> ((#Failed(..), #Some(_))) { #True() } & (_) { #False() }
			is_better = fails && is_simpler(next.choices, choices())
			_ = update((before) { (best = @if(is_better, next, before.best), tried = before.tried + 1) })
			is_better
		}
		// From the end to the start, because what comes later depends on what comes before.
		leave_out = (width : Int, from : Int) -> () {
			now = choices()
			narrower = @if(width > 8, width / 2, width - 1)
			@if(width == 0 || is_done(), (), @if(from < 0, leave_out(narrower, arrays.length(now) - narrower), {
				_ = improves(arrays.append(arrays.take(now, from), arrays.skip(now, from + width)))
				leave_out(width, math.min(from, arrays.length(choices())) - @if(width > 8, width / 2, 1))
			}))
		}
		// Between a choice that does not fail, as far as is known, and the one that does.
		halve = (index : Int, low : Int) -> () {
			now = choices()
			high = options.default_value(arrays.get(now, index), 0)
			@if(high - low <= 1 || is_done(), (), {
				middle = low + { high - low } / 2
				less = arrays.set(now, index, middle)
				// The next choice is often one below a limit that this one sets, so it also tries the greatest.
				lowered = improves(less)
					|| { index + 1 < arrays.length(now) && improves(arrays.set(less, index + 1, math.max_int)) }
				halve(index, @if(lowered, low, middle))
			})
		}
		make_less = (index : Int) -> () {
			now = choices()
			@if(index >= arrays.length(now) || is_done(), (), {
				@if(arrays.at(now, index) <= 0 || improves(arrays.set(now, index, 0)), (), halve(index, 0))
				make_less(index + 1)
			})
		}
		shrink_again = () -> () {
			before = choices()
			leave_out(arrays.length(before), 0)
			make_less(0)
			@if(choices() == before || is_done(), (), shrink_again())
		}
		shrink_again()
		get().best
	})
}

// Whether the choices 'first' are simpler than 'second': fewer, or as many of which the first that differs is less.
is_simpler = (first : Array[Int], second : Array[Int]) -> Bool {
	compare((arrays.length(first), first), (arrays.length(second), second)) < 0
}

// snapshot fails the test unless 'actual' is the text of the file 'name' in the directory 'snapshots' of the project,
// for a text that is easier to review than to write, such as a document or generated code:
//
//     testing.snapshot(json.stringify(document, indent = "\t") <> "\n", "openapi.json")
//
// 'i test --update' writes the files whose text is another one now, or that are not there. Review what has changed.
snapshot = (actual : String, name : String) <- (test : #Test, _ : #Fail[String]) -> () {
	path = paths.join("snapshots", name)
	stored = real(() <- (files : #Files) { catch(() { files.read(path) }) })
	text = stored |> (#Ok(contents)) { strings.replace(contents, "\r\n", "\n") } & (#Error(_ : files.FileError)) { "" }
	(stored, text == actual, test.world.updates)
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
		 & (#Error(failure : files.FileError)) { raise("The snapshot '" <> name <> "' cannot be written: " <> show(failure)) }
	 }
	 & ((#Error(files.#NotFound(..)), _, _)) { raise("There is no snapshot '" <> name <> "'. 'i test --update' writes it.") }
	 & ((#Error(failure), _, _)) { raise("The snapshot '" <> name <> "' cannot be read: " <> show(failure)) }
	 & ((#Ok(_), _, _)) { raise("The text is not that of the snapshot '" <> name <> "':\n" <> difference(text, actual)) }
}

// benchmark runs 'body' as a step that measures how long it takes, and how many bytes it allocates:
//
//     sorting = () {
//         numbers = random.shuffle(arrays.range(0, 1000))
//         testing.benchmark("sort 1,000 numbers", () { arrays.sort(numbers) })
//     }
//
// It measures for 'i test --bench', which runs one test at a time, as a release build. Other runs call 'body' once, so
// that it stays correct. What 'body' returns is not used. Calling a function takes a few nanoseconds of its own.
benchmark = [A, E, N](name : String, body : () <- (..N, #Test, #Fail[E]) -> A) <- (test : #Test) -> () {
	full = test.name <> "/" <> name
	finish = test.begin(full)
	states.cell(arrays.of[Float](), (get, put, _) {
		outcome = observe(full, test.world, unreported, #None(), () {
			@if(test.world.measures, put(measure(body) <- (test.world.foreign)), {
				_ = body()
				()
			})
		})
		at = (index : Int) { arrays.at(get(), index) }
		is_measured = outcome == #Passed() && test.world.measures
		finish(@if(is_measured, #Measured(median = at(0), least = at(1), most = at(2), bytes = at(3)), outcome))
		outcome |> (#Failed(..)) { test.note_failure() } & (_) { () }
	})
}

// A step that no report shows.
unreported = (_ : String) -> (Outcome) -> () { (_) { () } }

// skip ends the test, which has then neither passed nor failed, such as one that this computer cannot run.
skip = (message : String) <- (test : #Test) -> Never { test.skip(message) }

// real runs 'body' with the real world instead of that of the test, such as to reach a server. A service that the test
// has named is still that of the test, so 'body' names those that it uses itself:
//
//     now = testing.real(() <- (clock : #Clock) { clock.now() })
real = [A, N](
	body : () <- (..N, #Console, #Files, #Clock, #Random, #Process, commands.#Commands, #Log, #Telemetry, #Network) -> A,
) <- (test : #Test) -> A {
	world = test.world
	outside(() {
		body() <- (
			world.console,
			world.files,
			world.clock,
			world.random,
			world.process,
			world.commands,
			world.log,
			world.telemetry,
			world.network,
		)
	})
}

// Runs a test or a step within a limit, if there is one, and tells 'begin' how it ends.
observe = [E, N](
	name  : String,
	world : World,
	begin : (String) -> (Outcome) -> (),
	limit : Option[time.#Duration],
	body  : () <- (..N, #Test, #Fail[E]) -> (),
) -> End {
	states.cell(0, (failed_steps, _, update) {
		note_failure = () {
			_ = update((count) { count + 1 })
			()
		}
		finish = begin(name)
		end = attempt(options.map(limit, (most) { most.milliseconds }), (exit : (E) -> Never, skip : (String) -> Never) {
			test = #Test(name = name, begin = begin, note_failure = note_failure, skip = skip, world = world)
			body() <- (test, #Fail(raise = exit))
		}) <- (world.foreign)
		outcome = end
			|> (#Some(#Passed())) { end_of_steps(failed_steps()) }
			 & (#Some(other)) { other }
			 & (#None()) { unfinished(limit) }
		finish(outcome)
		outcome
	})
}

// How a test has ended whose body has returned, after 'count' of its steps have failed.
end_of_steps : (Int) -> End =
	  (0) { #Passed() }
	& (1) { failure("One of its steps failed.") }
	& (count) { failure(show(count) <> " of its steps failed.") }

// How a test or a step has ended that did not end, within its limit if it has one.
unfinished : (Option[time.#Duration]) -> End =
	  (#Some(limit)) { failure("It did not end within " <> time.describe(limit) <> ".") }
	& (#None()) { failure("It did not end.") }

// A failure that no place in the source has caused.
failure = (message : String) -> End { #Failed(message = message, places = () { arrays.of() }) }

// A #Case is a test with its name, for 'main'. 'code' identifies what it runs. It is empty if nobody can tell what the
// test reads, so that its result says nothing about the next run.
#Case = (name = String, code = String, run = (World, Option[time.#Duration]) -> Report)

Report = (results = Array[TestResult], output = String)

// case makes a test of a function, and of what a test provides. 'i test' runs a program that calls it for each test.
case = [E](
	name : String,
	code : String,
	body : () <- (#Console, #Files, #Clock, #Random, #Process, #Log, #Telemetry, #Foreign, scopes.#Scope, #Test, #Fail[E]) -> (),
) -> #Case {
	#Case(name = name, code = code, run = (world, limit) {
		capture_output((console) {
			nothing : Progress = maps.empty()
			states.cell(nothing, (get, _, update) {
				now = world.clock.ticks
				begin = (name : String) -> (Outcome) -> () {
					start = now()
					waiting = (name = name, outcome = #Running(), milliseconds = start)
					// The number of the results before it, which no other step gets.
					index = maps.size(update((all_results) { maps.insert(all_results, maps.size(all_results), waiting) })) - 1
					(outcome : Outcome) {
						ended = (name = name, outcome = outcome, milliseconds = now() - start)
						_ = update((all_results) { maps.insert(all_results, index, ended) })
						()
					}
				}
				_ = observe(name, world, begin, limit, () { run_alone(console, body) })
				end = now()
				arrays.map(maps.values(get()), (noted) -> TestResult {
					noted.outcome
					|> (#Running()) { (name = noted.name, outcome = unfinished(limit), milliseconds = end - noted.milliseconds) }
					 & (outcome) { (name = noted.name, outcome = outcome, milliseconds = noted.milliseconds) }
				})
			})
		})
	})
}

// Runs 'body' with a console that keeps what is written, errors as well, in the order in which it is written.
capture_output = [A, N](body : (#Console) <- (..N) -> A) -> (results = A, output = String) {
	nothing : List[String] = #Nil()
	states.cell(nothing, (get, _, update) {
		add = (text : String) {
			_ = update((before) { #Cons(text, before) })
			()
		}
		results = body(#Console(write = add, write_error = add, read_line = () { #None() }, read_all = () { "" }))
		(results = results, output = strings.join(arrays.reverse(lists.to_array(get())), ""))
	})
}

// The time at which the clock of a test starts: the start of the year 2000, in milliseconds since 1970.
test_start = 946684800000

// Runs a test in a world of its own.
run_alone = [E](
	console : #Console,
	body    : () <- (#Console, #Files, #Clock, #Random, #Process, #Log, #Telemetry, #Foreign, scopes.#Scope, #Test, #Fail[E]) -> (),
) <- (test : #Test, _ : #Fail[E]) -> () {
	messages = log.to(console.write_error)
	clock.virtual(test_start, () {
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
Tally = (passed = Int, cached = Int, failed = Int, skipped = Int)

// main runs the tests and reports them in their order. The status is 1 if one has failed.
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
	numbers   : #Random,
	process   : #Process,
	runner    : commands.#Commands,
	log       : #Log,
	telemetry : #Telemetry,
	network   : #Network,
	foreign   : #Foreign,
) -> Int {
	arguments = process.arguments()
	measures = arrays.contains(arguments, "--bench")
	number_option = (name : String, usual : Int) {
		option(arguments, name) |> options.flat_map(strings.parse_int) |> options.default_value(usual)
	}
	world = (
		console   = console,
		files     = files,
		clock     = clock,
		random    = numbers,
		process   = process,
		commands  = runner,
		log       = log,
		telemetry = telemetry,
		network   = network,
		foreign   = foreign,
		seed      = number_option("--seed=", 0),
		updates   = arrays.contains(arguments, "--update"),
		measures  = measures,
	)
	filter = options.default_value(option(arguments, "--filter="), "")
	is_json = arrays.contains(arguments, "--json")
	report = @if(is_json, to_json, {
		verbose = arrays.contains(arguments, "--verbose")
		(result : TestResult, output : String) { to_text(result, output, verbose = verbose) }
	})
	chosen = arrays.filter(cases, (one) { strings.contains(one.name, filter) })
	start = clock.ticks()
	@if(arrays.is_empty(chosen), console.write_error("No test has a name that contains '" <> filter <> "'.\n"), ())
	place = option(arguments, "--results=")
	before = place |> options.map(cache.load) |> options.default_value(maps.empty())
	usable = @if(arrays.contains(arguments, "--fresh"), maps.empty(), before)
	seconds = number_option("--timeout=", @if(measures, 0, 60))
	limit = @if(seconds > 0, #Some(time.seconds(seconds)), #None())
	(tally, passed) = run_all(chosen, world, limit, usable, keeps = options.is_some(place), report)
	options.each(place, (path) { keep_passed(path, cases, chosen, before, passed) })
	@if(arrays.contains(arguments, "--coverage"), report_coverage(is_json = is_json), ())
	print(summary(tally, clock.ticks() - start, is_json = is_json))
	@if(tally.failed > 0, 1, 0)
}

// Writes to 'path' the tests that have passed, and keeps those from before that have not run this time.
keep_passed = (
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
		 & (#Error(failure : files.FileError)) {
			console.write_error("'" <> path <> "' cannot be written: " <> show(failure) <> "\n")
		 }
	})
}

// Reports what the tests have not reached, and writes it for other programs.
report_coverage = (is_json : Bool) <- (console : #Console, files : #Files) -> () {
	covered = coverage.covered()
	console.write(@if(is_json, coverage.to_json(covered), coverage.to_text(covered)))
	path = paths.join("obj", "test", "coverage.lcov")
	catch(() { files.write(path, coverage.to_lcov(covered)) })
	|> (#Ok(_)) { () }
	 & (#Error(failure : files.FileError)) {
		console.write_error("'" <> path <> "' cannot be written: " <> show(failure) <> "\n")
	 }
}

// Runs a test, or reports what 'known' says about it if that is still true. If the test has passed and its result is to
// be kept, the second value is what there is to keep.
run_once = (
	one   : #Case,
	world : World,
	limit : Option[time.#Duration],
	known : #Map[String, cache.Kept],
	keeps : Bool,
) <- (files : #Files, process : #Process) -> (Report, Option[cache.Kept]) {
	code = one.code <> " " <> show(world.seed)
	// Whether the test took then no longer than it may take now.
	is_fast_enough = (kept : cache.Kept) -> Bool {
		options.map(limit, (most) { arrays.at(kept.steps, 0).milliseconds <= most.milliseconds })
		|> options.default_value(#True())
	}
	is_usable = (kept : cache.Kept) { kept.code == code && is_fast_enough(kept) && cache.is_current(kept) }
	run = () -> (Report, Option[cache.Kept]) {
		(value = report, asked = asked) = cache.watched(
			world.console,
			files,
			process,
			world.commands,
			(console, files, process, runner) {
				one.run((..world, console = console, files = files, process = process, commands = runner), limit)
			},
		)
		has_passed = arrays.all(report.results, (result) { result.outcome == #Passed() })
		steps = arrays.map(report.results, (result) { (name = result.name, milliseconds = result.milliseconds) })
		(report, @if(has_passed, #Some((code = code, steps = steps, asked = asked)), #None()))
	}
	@if(keeps && one.code != "", {
		maps.get(known, one.name)
		|> (#Some(kept) ? is_usable(kept)) {
			again = arrays.map(kept.steps, (step) -> TestResult {
				(name = step.name, outcome = #Cached(), milliseconds = step.milliseconds)
			})
			((results = again, output = ""), #Some(kept))
		}
		 & (_) { run() }
	}, (one.run(world, limit), #None()))
}

// Runs several tests at a time, and reports each when those before it have been reported. The second value is what
// there is to keep.
run_all = (
	cases  : Array[#Case],
	world  : World,
	limit  : Option[time.#Duration],
	known  : #Map[String, cache.Kept],
	keeps  : Bool,
	report : (TestResult, String) -> String,
) <- (_ : #Console, _ : #Files, _ : #Process) -> (Tally, Array[(String, cache.Kept)]) {
	reports = arrays.map(cases, (_) { queues.unbounded[Report]() })
	(kept, tally) = tasks.both(
		() {
			tasks.map(arrays.range(0, arrays.length(cases)), (index) {
				one = arrays.at(cases, index)
				(done, kept) = run_once(one, world, limit, known, keeps = keeps)
				arrays.at(reports, index).offer(done)
				options.map(kept, (kept) { (one.name, kept) })
			}, concurrency = @if(world.measures, 1, 16))
		},
		() {
			none = (passed = 0, cached = 0, failed = 0, skipped = 0)
			arrays.fold(reports, none, (before : Tally, next : queues.#Queue[Report]) -> Tally {
				next.take() |> (#Some(done)) { write_report(done, before, report) } & (#None()) { before }
			})
		},
	)
	(tally, arrays.choose(kept, (one) { one }))
}

// Reports a test, with what it wrote, and then its steps, and counts them.
write_report = (done : Report, before : Tally, report : (TestResult, String) -> String) <- (console : #Console) -> Tally {
	arrays.fold(arrays.indexed(done.results), before, (tally, (index, result)) {
		console.write(report(result, @if(index == 0, done.output, "")))
		counted(tally, result.outcome)
	})
}

// The tally with one more test of this outcome.
counted = (tally : Tally, outcome : Outcome) -> Tally {
	outcome
	|> (_ : #Passed | #Measured) { (..tally, passed = tally.passed + 1) }
	 & (#Cached()) { (..tally, passed = tally.passed + 1, cached = tally.cached + 1) }
	 & (#Skipped(..)) { (..tally, skipped = tally.skipped + 1) }
	 & (#Failed(..)) { (..tally, failed = tally.failed + 1) }
}

// The value of the argument that starts with 'name', such as '--filter=', after it.
option = (arguments : Array[String], name : String) -> Option[String] {
	arrays.find(arguments, (argument) { strings.starts_with(argument, name) })
	|> options.map((argument) { strings.skip(argument, strings.length(name)) })
}

// Three digits of a number of nanoseconds, in the unit that fits.
format_nanoseconds = (nanoseconds : Float) -> String {
	(value, unit) = nanoseconds
		|> (_ ? nanoseconds < 1.0e3) { (nanoseconds, " ns") }
		 & (_ ? nanoseconds < 1.0e6) { (nanoseconds / 1.0e3, " µs") }
		 & (_ ? nanoseconds < 1.0e9) { (nanoseconds / 1.0e6, " ms") }
		 & (_) { (nanoseconds / 1.0e9, " s") }
	strings.format(value, @if(value < 10.0, 2, @if(value < 100.0, 1, 0))) <> unit
}

format_milliseconds = (milliseconds : Int) -> String { time.describe(time.milliseconds(milliseconds)) }

// The report of a test or a step as lines of text. One that passed or was skipped has none without 'verbose'.
to_text = (result : TestResult, output : String, verbose : Bool) -> String {
	name = result.name <> " (" <> format_milliseconds(result.milliseconds) <> ")\n"
	result.outcome
	|> (#Passed()) { @if(verbose, "passed " <> name, "") }
	 & (#Cached()) { @if(verbose, "passed " <> result.name <> " (cached)\n", "") }
	 & (#Measured(median, least, most, bytes)) {
		range = " (" <> format_nanoseconds(least) <> " to " <> format_nanoseconds(most) <> ")"
		result.name <> ": " <> format_nanoseconds(median) <> range <> ", " <> show(to_int(bytes)) <> " bytes\n"
	 }
	 & (#Skipped(message)) { @if(verbose, "skipped " <> name <> indented(message, "    "), "") }
	 & (#Failed(message, places)) {
		trace = arrays.map(places(), (place) { "    at " <> place <> "\n" })
		written = @if(output == "", "", "    It wrote:\n" <> indented(output, "        "))
		"failed " <> name <> indented(message, "    ") <> strings.join(trace, "") <> written
	 }
}

// The text with 'margin' before each of its lines, each of which ends with a line break.
indented = (text : String, margin : String) -> String {
	lines = strings.split(strings.trim_end(text), "\n")
	strings.join(arrays.map(lines, (line) { margin <> line <> "\n" }), "")
}

// The report of a test or a step as a line of JSON.
to_json = (result : TestResult, output : String) -> String {
	common = (word : "passed" | "failed" | "skipped") {
		arrays.of(("test", result.name), ("outcome", word), ("milliseconds", result.milliseconds))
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

// The line at the end of a report that counts the tests.
summary = (tally : Tally, milliseconds : Int, is_json : Bool) -> String {
	@if(is_json, json.stringify(json.object(
		passed       = tally.passed,
		cached       = tally.cached,
		failed       = tally.failed,
		skipped      = tally.skipped,
		milliseconds = milliseconds,
	)), {
		skipped = @if(tally.skipped == 0, "", ", " <> show(tally.skipped) <> " skipped")
		failed = @if(tally.failed == 0, "", ", " <> show(tally.failed) <> " failed")
		cached = @if(
			tally.cached == 0,
			"",
			@if(tally.cached == tally.passed, ", all cached", ", " <> show(tally.cached) <> " of them cached"),
		)
		show(tally.passed) <> " passed" <> cached <> failed <> skipped <> " (" <> format_milliseconds(milliseconds) <> ")"
	})
}
